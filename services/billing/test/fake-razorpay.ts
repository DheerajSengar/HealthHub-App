// A stand-in for the parts of Razorpay's API that Billing uses, shaped after Razorpay's documentation (orders, payments,
// capture, refunds with X-Refund-Idempotency). It is NOT Razorpay: it only lets the whole flow run without keys or network.
// What it cannot show: how the real service behaves. That needs a rzp_test_ key (see README).
import { createHmac } from 'node:crypto';
import { createServer, IncomingMessage, Server, ServerResponse } from 'node:http';

export interface FakeOrder {
  id: string;
  amount: number;
  currency: string;
  receipt: string;
}
export interface FakePayment {
  id: string;
  order_id: string;
  amount: number;
  currency: string;
  status: 'created' | 'authorized' | 'captured' | 'refunded' | 'failed';
  error_code?: string;
}

export class FakeRazorpay {
  readonly keyId = 'rzp_test_FakeKey12345';
  readonly keySecret = 'fake_key_secret_for_tests';
  readonly webhookSecret = 'fake_webhook_secret_for_tests';
  url = '';
  orders = new Map<string, FakeOrder>();
  payments = new Map<string, FakePayment>();
  /** idempotency key -> refund id */
  refundKeys = new Map<string, string>();
  refunds: { paymentId: string; amount: number; key: string }[] = [];
  /** Set to a status code to make every call fail with it (a gateway outage). */
  failWith: number | null = null;
  calls: string[] = [];
  private server!: Server;
  private n = 0;

  async start(): Promise<void> {
    this.server = createServer((req, res) => void this.handle(req, res));
    await new Promise<void>((r) => this.server.listen(0, '127.0.0.1', r));
    this.url = `http://127.0.0.1:${(this.server.address() as { port: number }).port}`;
  }
  async stop(): Promise<void> {
    await new Promise((r) => this.server.close(r));
  }

  // ---- what a customer, and the gateway itself, would do
  /** The customer pays (or fails to pay) against an order. Amount defaults to the order's. */
  pay(orderId: string, status: FakePayment['status'] = 'captured', amount?: number): FakePayment {
    const order = this.orders.get(orderId)!;
    const p: FakePayment = { id: `pay_Fake${String(++this.n).padStart(6, '0')}`, order_id: orderId, amount: amount ?? order.amount, currency: order.currency, status };
    if (status === 'failed') p.error_code = 'BAD_REQUEST_ERROR';
    this.payments.set(p.id, p);
    return p;
  }
  /** What checkout hands the app after a successful payment. */
  checkoutSignature(orderId: string, paymentId: string): string {
    return createHmac('sha256', this.keySecret).update(`${orderId}|${paymentId}`).digest('hex');
  }
  /** A webhook delivery: the raw body and the signature header the gateway would send. */
  webhook(event: string, p: FakePayment): { raw: string; signature: string } {
    const raw = JSON.stringify({ entity: 'event', event, contains: ['payment'], payload: { payment: { entity: p } }, created_at: 1 });
    return { raw, signature: createHmac('sha256', this.webhookSecret).update(raw).digest('hex') };
  }

  // ---- the API
  private async handle(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const chunks: Buffer[] = [];
    for await (const c of req) chunks.push(c as Buffer);
    const body = chunks.length ? JSON.parse(Buffer.concat(chunks).toString('utf8')) : {};
    const send = (status: number, json: unknown) => {
      res.writeHead(status, { 'content-type': 'application/json' });
      res.end(JSON.stringify(json));
    };
    const fail = (status: number, description: string) => send(status, { error: { code: 'BAD_REQUEST_ERROR', description } });
    const path = (req.url ?? '').split('?')[0];
    this.calls.push(`${req.method} ${path}`);
    if (this.failWith) return fail(this.failWith, 'gateway is down');
    const expected = 'Basic ' + Buffer.from(`${this.keyId}:${this.keySecret}`).toString('base64');
    if (req.headers.authorization !== expected) return send(401, { error: { code: 'BAD_REQUEST_ERROR', description: 'Authentication failed' } });

    if (req.method === 'POST' && path === '/v1/orders') {
      if (!Number.isInteger(body.amount) || body.amount < 100) return fail(400, 'Order amount less than minimum amount allowed');
      if (typeof body.receipt === 'string' && (body.receipt.length > 40 || [...this.orders.values()].some((o) => o.receipt === body.receipt))) return fail(400, 'Duplicate or invalid receipt');
      const o: FakeOrder = { id: `order_Fake${String(++this.n).padStart(6, '0')}`, amount: body.amount, currency: body.currency, receipt: body.receipt };
      this.orders.set(o.id, o);
      return send(200, { ...o, entity: 'order', status: 'created' });
    }
    const m = /^\/v1\/payments\/([A-Za-z0-9_]+)(\/capture|\/refund)?$/.exec(path);
    if (m) {
      const p = this.payments.get(m[1]);
      if (!p) return fail(400, 'The id provided does not exist');
      if (req.method === 'GET' && !m[2]) return send(200, { ...p, entity: 'payment' });
      if (req.method === 'POST' && m[2] === '/capture') {
        if (p.status !== 'authorized') return fail(400, 'This payment is not in authorized state');
        if (body.amount !== p.amount) return fail(400, 'Capture amount must be equal to the amount authorized');
        p.status = 'captured';
        return send(200, { ...p, entity: 'payment' });
      }
      if (req.method === 'POST' && m[2] === '/refund') {
        const key = String(req.headers['x-refund-idempotency'] ?? '');
        if (key.length < 10 || !/^[A-Za-z0-9_-]+$/.test(key)) return fail(400, 'Invalid idempotency key');
        const seen = this.refundKeys.get(key);
        if (seen) return send(200, { id: seen, entity: 'refund', payment_id: p.id, amount: body.amount });
        if (p.status === 'refunded') return fail(400, 'The payment has been fully refunded already');
        if (p.status !== 'captured') return fail(400, 'The payment status should be captured for action to be taken');
        const id = `rfnd_Fake${String(++this.n).padStart(6, '0')}`;
        this.refundKeys.set(key, id);
        this.refunds.push({ paymentId: p.id, amount: body.amount ?? p.amount, key });
        p.status = 'refunded';
        return send(200, { id, entity: 'refund', payment_id: p.id, amount: body.amount ?? p.amount });
      }
    }
    return fail(404, 'The requested URL was not found on the server');
  }
}

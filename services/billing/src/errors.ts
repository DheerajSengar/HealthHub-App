/** Carries an HTTP status and a stable machine-readable code (the app switches on `code`, never on the message). */
export class PaymentError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
    readonly details: Record<string, unknown> = {},
  ) {
    super(message);
  }
}

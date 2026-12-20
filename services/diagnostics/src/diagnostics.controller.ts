import { ArgumentsHost, Body, Catch, Controller, ExceptionFilter, Get, HttpCode, HttpException, Param, Post, Query, Req, Res, UseGuards } from '@nestjs/common';
import { bodyErrorOf, clientErrorOf, errorFields, safeMessage } from '@careconnect/platform';
import { AuthGuard, AuthUser, Roles } from './auth';
import * as catalog from './catalog';
import { log } from './log';
import * as orders from './orders';

/** Maps errors to HTTP. Unknown errors become opaque 500s; addresses, names and results are never logged or echoed. */
@Catch()
export class DiagnosticsErrorFilter implements ExceptionFilter {
  catch(e: unknown, host: ArgumentsHost) {
    const res = host.switchToHttp().getResponse();
    if (e instanceof orders.LabError) return void res.status(e.status).json({ code: e.code, message: e.message });
    const body = bodyErrorOf(e);
    if (body) return void res.status(body.status).json({ code: body.code, message: body.message });
    if (e instanceof HttpException) {
      return void res.status(e.getStatus()).json({ code: 'HTTP_' + e.getStatus(), message: safeMessage(e.getStatus(), e.message) });
    }
    const client = clientErrorOf(e);
    if (client) return void res.status(client.status).json({ code: client.code, message: client.message });
    log.error('unhandled error', errorFields(e));
    res.status(500).json({ code: 'INTERNAL', message: 'Something went wrong' });
  }
}

type Me = { user: AuthUser };

/** Everything is scoped by the user id in the token: another person's order id is simply "not found". */
@Controller('v1/labs')
@UseGuards(AuthGuard)
export class DiagnosticsController {
  @Get()
  @Roles('patient')
  info() {
    return {
      available: orders.labsOn(),
      payment: 'pay_at_centre',
      centre: orders.centre(),
      categories: catalog.CATEGORIES,
      notice: 'Book a time, visit the lab centre and give your sample. Your doctor enters the results and they appear here in the app.',
    };
  }

  @Get('catalog')
  @Roles('patient')
  search(@Query('q') q?: string, @Query('category') category?: string) {
    return { items: catalog.search(typeof q === 'string' ? q.slice(0, 60) : undefined, typeof category === 'string' ? category : undefined) };
  }

  @Get('catalog/:id')
  @Roles('patient')
  item(@Param('id') id: string) {
    const item = catalog.find(id);
    if (!item) throw new orders.LabError(404, 'NOT_FOUND', 'Test not found.');
    return catalog.describe(item);
  }

  @Get('slots')
  @Roles('patient')
  async slots() {
    return { slots: await orders.slots() };
  }

  @Post('orders')
  @Roles('patient')
  async book(@Req() req: Me, @Body() body: Record<string, unknown>, @Res({ passthrough: true }) res: { status(n: number): unknown }) {
    const { order, created } = await orders.book(req.user.id, body ?? {});
    res.status(created ? 201 : 200); // booking again with the same order id returns the same order
    return order;
  }

  @Get('orders')
  @Roles('patient')
  async list(@Req() req: Me) {
    return { orders: await orders.list(req.user.id) };
  }

  @Get('orders/:id')
  @Roles('patient')
  get(@Req() req: Me, @Param('id') id: string) {
    return orders.get(req.user.id, id);
  }

  @Post('orders/:id/cancel')
  @Roles('patient')
  @HttpCode(200)
  cancel(@Req() req: Me, @Param('id') id: string) {
    return orders.cancel(req.user.id, id);
  }

  @Get('orders/:id/report')
  @Roles('patient')
  report(@Req() req: Me, @Param('id') id: string) {
    return orders.report(req.user.id, id);
  }

  // ---- The lab desk: doctors (and admins) see who is coming, mark the sample as taken and enter the results.
  @Get('desk/orders')
  @Roles('doctor', 'admin')
  deskList(@Query('status') status?: string, @Query('q') q?: string) {
    return orders.deskList(status, typeof q === 'string' ? q.slice(0, 60) : undefined);
  }

  @Get('desk/orders/:id')
  @Roles('doctor', 'admin')
  deskGet(@Param('id') id: string) {
    return orders.deskGet(id);
  }

  @Post('desk/orders/:id/collect')
  @Roles('doctor', 'admin')
  @HttpCode(200)
  deskCollect(@Req() req: Me, @Param('id') id: string) {
    return orders.deskCollect(id, req.user.id);
  }

  @Post('desk/orders/:id/report')
  @Roles('doctor', 'admin')
  @HttpCode(200)
  deskReport(@Req() req: Me, @Param('id') id: string, @Body() body: Record<string, unknown>) {
    return orders.deskReport(id, req.user.id, body ?? {});
  }
}

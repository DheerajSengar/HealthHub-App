import {
  ArgumentsHost,
  BadRequestException,
  Body,
  Catch,
  Controller,
  ExceptionFilter,
  Get,
  HttpCode,
  HttpException,
  HttpStatus,
  Param,
  ParseUUIDPipe,
  Post,
  Req,
  UseGuards,
} from '@nestjs/common';
import { AuthGuard, AuthUser, Roles } from './auth';
import * as repo from './repository';

/** Maps errors to HTTP. Unknown errors become opaque 500s: no internals (and never card data) in responses. */
@Catch()
export class PaymentErrorFilter implements ExceptionFilter {
  catch(e: unknown, host: ArgumentsHost) {
    const res = host.switchToHttp().getResponse();
    if (e instanceof repo.PaymentError) {
      res.status(e.status).json({ code: e.code, message: e.message, ...e.details });
      return;
    }
    if (e instanceof HttpException) {
      res.status(e.getStatus()).json({ code: 'HTTP_' + e.getStatus(), message: e.message });
      return;
    }
    console.error(e);
    res.status(HttpStatus.INTERNAL_SERVER_ERROR).json({ code: 'INTERNAL', message: 'Something went wrong' });
  }
}

@Controller('v1')
@UseGuards(AuthGuard)
export class PaymentsController {
  @Get('payments/mine')
  @Roles('patient')
  async mine(@Req() req: { user: AuthUser }) {
    return { payments: await repo.listMine(req.user.id) };
  }

  @Get('payments/by-appointment/:appointmentId')
  @Roles('patient')
  getForAppointment(@Req() req: { user: AuthUser }, @Param('appointmentId', ParseUUIDPipe) appointmentId: string) {
    return repo.getForAppointment(req.user.id, appointmentId);
  }

  /** Takes one payment attempt. `simulate` is honoured only by the sandbox gateway (it picks the test outcome). */
  @Post('payments/by-appointment/:appointmentId/pay')
  @Roles('patient')
  @HttpCode(200)
  pay(
    @Req() req: { user: AuthUser },
    @Param('appointmentId', ParseUUIDPipe) appointmentId: string,
    @Body() body: { simulate?: unknown },
  ) {
    const simulate = body?.simulate;
    if (simulate !== undefined && simulate !== 'success' && simulate !== 'decline') {
      throw new BadRequestException("simulate must be 'success' or 'decline'");
    }
    return repo.pay(req.user.id, appointmentId, simulate);
  }
}

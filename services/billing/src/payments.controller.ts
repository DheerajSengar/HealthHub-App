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
  Query,
  Req,
  UseGuards,
} from '@nestjs/common';
import { bodyErrorOf, clientErrorOf, errorFields, safeMessage } from '@careconnect/platform';
import { AuthGuard, AuthUser, Roles } from './auth';
import { log } from './log';
import * as repo from './repository';
import * as wallet from './wallet';

/** Maps errors to HTTP. Unknown errors become opaque 500s: no internals (and never card data) in responses. */
@Catch()
export class PaymentErrorFilter implements ExceptionFilter {
  catch(e: unknown, host: ArgumentsHost) {
    const res = host.switchToHttp().getResponse();
    if (e instanceof repo.PaymentError) {
      res.status(e.status).json({ code: e.code, message: e.message, ...e.details });
      return;
    }
    const body = bodyErrorOf(e);
    if (body) {
      res.status(body.status).json({ code: body.code, message: body.message });
      return;
    }
    if (e instanceof HttpException) {
      res.status(e.getStatus()).json({ code: 'HTTP_' + e.getStatus(), message: safeMessage(e.getStatus(), e.message) });
      return;
    }
    // Problems the HTTP layer reports about the request itself (too large, not JSON...) are the client's, not ours.
    const client = clientErrorOf(e);
    if (client) {
      res.status(client.status).json({ code: client.code, message: client.message });
      return;
    }
    log.error('unhandled error', errorFields(e));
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

  /** Pays the whole amount from the person's wallet instead of a card. */
  @Post('payments/by-appointment/:appointmentId/pay-with-wallet')
  @Roles('patient')
  @HttpCode(200)
  payWithWallet(@Req() req: { user: AuthUser }, @Param('appointmentId', ParseUUIDPipe) appointmentId: string) {
    return repo.payWithWallet(req.user.id, appointmentId);
  }
}

/** Used by Identity when the person asks to delete their account. Always the caller's own wallet. */
@Controller('v1/account')
@UseGuards(AuthGuard)
export class AccountController {
  @Get('closing')
  @Roles('patient')
  async closing(@Req() req: { user: AuthUser }) {
    const w = await wallet.getWallet(req.user.id, 1);
    return { walletMinor: w.balanceMinor, currency: w.currency };
  }
}

@Controller('v1/wallet')
@UseGuards(AuthGuard)
export class WalletController {
  /** Balance, limits and the newest history lines. Always the caller's own wallet: there is no id in the URL to tamper with. */
  @Get()
  @Roles('patient')
  get(@Req() req: { user: AuthUser }, @Query('limit') limit?: string) {
    return wallet.getWallet(req.user.id, limit === undefined ? 100 : Number(limit));
  }

  /** Adds money. The app sends the same `topupId` on every retry of one top-up, so it is only ever added once. */
  @Post('topups')
  @Roles('patient')
  @HttpCode(200)
  topUp(@Req() req: { user: AuthUser }, @Body() body: { topupId?: unknown; amountMinor?: unknown; simulate?: unknown }) {
    return wallet.topUp(req.user.id, body);
  }
}

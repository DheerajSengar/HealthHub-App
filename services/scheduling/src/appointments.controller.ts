import {
  ArgumentsHost,
  BadRequestException,
  Body,
  Catch,
  Controller,
  ExceptionFilter,
  Get,
  Headers,
  HttpException,
  HttpStatus,
  Param,
  ParseUUIDPipe,
  Post,
  Put,
  Query,
  Req,
  UseGuards,
} from '@nestjs/common';
import { bodyErrorOf, clientErrorOf, errorFields, safeMessage } from '@careconnect/platform';
import { AuthGuard, AuthUser, Roles } from './auth';
import { log } from './log';
import * as repo from './repository';
import { openVisitsOf } from './user-events';
import { IllegalTransitionError, MAX_FEE_MINOR, withinBookingHorizon } from './domain/appointment';
import { AvailabilityRule } from './domain/slots';
import { parseForMember } from './domain/for-member';

/** Maps domain errors to HTTP so controllers stay thin. Unknown errors become opaque 500s (no internals leaked). */
@Catch()
export class DomainErrorFilter implements ExceptionFilter {
  catch(e: unknown, host: ArgumentsHost) {
    const res = host.switchToHttp().getResponse();
    let status = HttpStatus.INTERNAL_SERVER_ERROR;
    let code = 'INTERNAL';
    let message = 'Something went wrong';

    const body = bodyErrorOf(e);
    if (body) ({ status, code, message } = body);
    else if (e instanceof HttpException) {
      status = e.getStatus();
      code = 'HTTP_' + status;
      message = safeMessage(status, e.message);
    } else if (e instanceof repo.NotFoundError) [status, code, message] = [404, 'NOT_FOUND', e.message];
    else if (e instanceof repo.SlotUnavailableError) [status, code, message] = [409, 'SLOT_UNAVAILABLE', e.message];
    else if (e instanceof repo.ForbiddenError) [status, code, message] = [403, 'FORBIDDEN', e.message];
    else if (e instanceof IllegalTransitionError) [status, code, message] = [409, 'ILLEGAL_TRANSITION', e.message];
    else if (e instanceof repo.IdempotencyMismatchError) [status, code, message] = [422, 'IDEMPOTENCY_KEY_REUSED', e.message];
    else if (e instanceof repo.TooManyHoldsError) [status, code, message] = [409, 'TOO_MANY_HOLDS', e.message];
    else if (e instanceof repo.OverlapError) [status, code, message] = [409, 'OVERLAPPING_APPOINTMENT', e.message];
    else if (e instanceof repo.VisitWindowError) [status, code, message] = [409, e.code, e.message];
    else {
      // Problems the HTTP layer reports about the request itself (too large, not JSON...) are the client's, not ours.
      const client = clientErrorOf(e);
      if (client) ({ status, code, message } = client);
      else log.error('unhandled error', errorFields(e));
    }

    res.status(status).json({ code, message });
  }
}

const isDate = (s: unknown): s is string => typeof s === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(s);

@Controller('v1')
@UseGuards(AuthGuard)
export class AppointmentsController {
  @Get('doctors/:doctorId/slots')
  async slots(@Param('doctorId') doctorId: string, @Query('from') from: string, @Query('days') days = '7') {
    if (!isDate(from)) throw new BadRequestException('from must be YYYY-MM-DD');
    const n = Number(days);
    if (!Number.isInteger(n) || n < 1 || n > 31) throw new BadRequestException('days must be 1..31');
    return { slots: await repo.listSlots(doctorId, from, n) };
  }

  @Get('doctors')
  async doctors(@Query('specialty') specialty?: string) {
    if (specialty !== undefined && (typeof specialty !== 'string' || specialty.length > 60)) {
      throw new BadRequestException('invalid specialty');
    }
    return { doctors: await repo.listDoctors(specialty || undefined) };
  }

  @Put('doctors/me/availability')
  @Roles('doctor')
  async setAvailability(@Req() req: { user: AuthUser }, @Body() body: any) {
    const rules: AvailabilityRule[] = body?.rules;
    const text = (v: unknown, max: number) => typeof v === 'string' && v.trim().length >= 1 && v.trim().length <= max;
    if (!text(body?.displayName, 100) || !text(body?.specialty, 60)) {
      throw new BadRequestException('displayName (1-100) and specialty (1-60) are required');
    }
    const ok =
      Array.isArray(rules) &&
      rules.length <= 50 &&
      rules.every(
        (r) =>
          Number.isInteger(r.weekday) && r.weekday >= 0 && r.weekday <= 6 &&
          Number.isInteger(r.startMinute) && r.startMinute >= 0 && r.startMinute < 1440 &&
          Number.isInteger(r.endMinute) && r.endMinute > r.startMinute && r.endMinute <= 1440 &&
          Number.isInteger(r.slotMinutes) && r.slotMinutes >= 5 && r.slotMinutes <= 120,
      ) &&
      Number.isInteger(body.feeMinor) && body.feeMinor >= 0 && body.feeMinor <= MAX_FEE_MINOR &&
      Number.isInteger(body.tzOffsetMin) && Math.abs(body.tzOffsetMin) <= 840;
    if (!ok) throw new BadRequestException('Invalid availability');
    await repo.setAvailability(
      req.user.id,
      { displayName: body.displayName.trim(), specialty: body.specialty.trim() },
      body.feeMinor,
      body.tzOffsetMin,
      rules.map((r) => ({ weekday: r.weekday, startMinute: r.startMinute, endMinute: r.endMinute, slotMinutes: r.slotMinutes })),
    );
    return { ok: true };
  }

  @Post('appointments')
  @Roles('patient')
  async book(
    @Req() req: { user: AuthUser },
    @Headers('idempotency-key') key: string | undefined,
    @Body() body: { doctorId?: string; startAt?: string; forMember?: unknown },
  ) {
    if (!key || key.length < 8 || key.length > 100) throw new BadRequestException('Idempotency-Key header required (8-100 chars)');
    const startAt = new Date(body?.startAt ?? '');
    if (!body?.doctorId || Number.isNaN(startAt.getTime())) throw new BadRequestException('doctorId and startAt required');
    if (!withinBookingHorizon(startAt, new Date())) throw new BadRequestException('Bookings open up to 60 days ahead');
    let forMember;
    try {
      forMember = parseForMember(body.forMember);
    } catch (e) {
      throw new BadRequestException((e as Error).message);
    }
    return repo.book(req.user.id, body.doctorId, startAt, key, forMember);
  }

  /** Used by Identity when the person asks to delete their account. Always the caller's own. */
  @Get('account/closing')
  @Roles('patient')
  async closing(@Req() req: { user: AuthUser }) {
    return { openVisits: await openVisitsOf(req.user.id) };
  }

  @Get('appointments/mine')
  async mine(@Req() req: { user: AuthUser }) {
    const role = req.user.roles.includes('doctor') ? 'doctor' : 'patient';
    return { appointments: await repo.listForUser(req.user.id, role) };
  }

  @Post('appointments/:id/cancel')
  @Roles('patient', 'doctor', 'admin')
  async cancel(@Req() req: { user: AuthUser }, @Param('id', ParseUUIDPipe) id: string) {
    const role = req.user.roles.includes('admin') ? 'admin' : req.user.roles.includes('doctor') ? 'doctor' : 'patient';
    return repo.transition(id, 'CANCELLED', { actorId: req.user.id, actorRole: role, reason: 'USER_CANCELLED' });
  }

  @Post('appointments/:id/start')
  @Roles('doctor')
  async start(@Req() req: { user: AuthUser }, @Param('id', ParseUUIDPipe) id: string) {
    return repo.transition(id, 'IN_CONSULT', { actorId: req.user.id, actorRole: 'doctor' });
  }

  @Post('appointments/:id/complete')
  @Roles('doctor')
  async complete(@Req() req: { user: AuthUser }, @Param('id', ParseUUIDPipe) id: string) {
    return repo.transition(id, 'COMPLETED', { actorId: req.user.id, actorRole: 'doctor' });
  }
}

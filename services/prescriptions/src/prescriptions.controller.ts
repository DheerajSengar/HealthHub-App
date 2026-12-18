import { ArgumentsHost, Body, Catch, Controller, ExceptionFilter, Get, HttpException, Param, Post, Put, Req, Res, UseGuards } from '@nestjs/common';
import { bodyErrorOf, clientErrorOf, errorFields, safeMessage } from '@careconnect/platform';
import { AuthGuard, AuthUser, Roles } from './auth';
import { log } from './log';
import * as rx from './prescriptions';

/** Maps errors to HTTP. Unknown errors become opaque 500s, and nothing a doctor typed is ever echoed. */
@Catch()
export class PrescriptionsErrorFilter implements ExceptionFilter {
  catch(e: unknown, host: ArgumentsHost) {
    const res = host.switchToHttp().getResponse();
    if (e instanceof rx.RxError) return void res.status(e.status).json({ code: e.code, message: e.message });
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
type Res = { status(n: number): unknown };

/** A patient reads their own prescriptions. Nobody else's, whatever the id. */
@Controller('v1/prescriptions')
@UseGuards(AuthGuard)
export class PatientPrescriptionsController {
  @Get()
  @Roles('patient')
  async mine(@Req() req: Me) {
    return { prescriptions: await rx.patientList(req.user.id) };
  }

  @Get(':id')
  @Roles('patient')
  async one(@Req() req: Me, @Param('id') id: string) {
    return rx.patientGet(req.user.id, id);
  }
}

/** A doctor writes and changes prescriptions for their own visits. */
@Controller('v1/doctor/prescriptions')
@UseGuards(AuthGuard)
export class DoctorPrescriptionsController {
  @Get()
  @Roles('doctor')
  async mine(@Req() req: Me) {
    return { prescriptions: await rx.doctorList(req.user.id) };
  }

  @Post()
  @Roles('doctor')
  async create(@Req() req: Me, @Body() body: unknown, @Res({ passthrough: true }) res: Res) {
    const { prescription, created } = await rx.create(req.user.id, body);
    res.status(created ? 201 : 200);
    if (created) log.info('prescription written', { id: prescription.id, visit: prescription.appointmentId, by: req.user.id, medicines: prescription.items.length });
    return prescription;
  }

  @Get(':id')
  @Roles('doctor')
  async one(@Req() req: Me, @Param('id') id: string) {
    return rx.doctorGet(req.user.id, id);
  }

  @Put(':id')
  @Roles('doctor')
  async revise(@Req() req: Me, @Param('id') id: string, @Body() body: unknown) {
    const p = await rx.revise(req.user.id, id, body);
    log.info('prescription changed', { id: p.id, revision: p.revision, by: req.user.id });
    return p;
  }

  @Post(':id/withdraw')
  @Roles('doctor')
  async withdraw(@Req() req: Me, @Param('id') id: string) {
    const p = await rx.withdraw(req.user.id, id);
    log.info('prescription withdrawn', { id: p.id, by: req.user.id });
    return p;
  }
}
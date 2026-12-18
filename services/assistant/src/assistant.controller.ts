import { ArgumentsHost, Body, Catch, Controller, Delete, ExceptionFilter, Get, HttpCode, HttpException, Param, Post, Put, Req, UseGuards } from '@nestjs/common';
import { bodyErrorOf, clientErrorOf, errorFields, safeMessage } from '@careconnect/platform';
import { AuthGuard, AuthUser, Roles } from './auth';
import * as chat from './chat';
import { scan as scanPhoto } from './scan';
import { log } from './log';

/** Maps errors to HTTP. Unknown errors become opaque 500s, and what a person asked is never logged or echoed. */
@Catch()
export class AssistantErrorFilter implements ExceptionFilter {
  catch(e: unknown, host: ArgumentsHost) {
    const res = host.switchToHttp().getResponse();
    if (e instanceof chat.ChatError) {
      if (e.retryAfterSec) res.set('Retry-After', String(e.retryAfterSec));
      return void res.status(e.status).json({ code: e.code, message: e.message });
    }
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

/** Everything is scoped by the user id in the token: another person's conversation id is simply "not found". */
@Controller('v1/assistant')
@UseGuards(AuthGuard)
export class AssistantController {
  @Get()
  @Roles('patient')
  info(@Req() req: Me) {
    return chat.info(req.user.id);
  }

  @Put('consent')
  @Roles('patient')
  consent(@Req() req: Me, @Body() body: { ai?: unknown; scan?: unknown }) {
    return chat.setConsent(req.user.id, body);
  }

  /** One photo of food or a medicine. Nothing is stored. */
  @Post('scan')
  @Roles('patient')
  @HttpCode(200)
  scan(@Req() req: Me, @Body() body: unknown) {
    return scanPhoto(req.user.id, body);
  }

  @Get('conversations')
  @Roles('patient')
  async list(@Req() req: Me) {
    return { conversations: await chat.listConversations(req.user.id) };
  }

  @Get('conversations/:id')
  @Roles('patient')
  get(@Req() req: Me, @Param('id') id: string) {
    return chat.getConversation(req.user.id, id);
  }

  @Delete('conversations/:id')
  @Roles('patient')
  @HttpCode(204)
  remove(@Req() req: Me, @Param('id') id: string) {
    return chat.deleteConversation(req.user.id, id);
  }

  @Delete('conversations')
  @Roles('patient')
  @HttpCode(204)
  removeAll(@Req() req: Me) {
    return chat.deleteAll(req.user.id);
  }

  @Post('messages')
  @Roles('patient')
  @HttpCode(200)
  send(@Req() req: Me, @Body() body: { conversationId?: unknown; messageId?: unknown; text?: unknown }) {
    return chat.send(req.user.id, body);
  }

  @Put('messages/:id/feedback')
  @Roles('patient')
  feedback(@Req() req: Me, @Param('id') id: string, @Body() body: { helpful?: unknown }) {
    return chat.feedback(req.user.id, id, body?.helpful);
  }
}

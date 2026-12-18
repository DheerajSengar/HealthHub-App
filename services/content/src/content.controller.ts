import { ArgumentsHost, Body, Catch, Controller, Delete, ExceptionFilter, Get, HttpCode, HttpException, Param, Post, Put, Req, Res, UseGuards } from '@nestjs/common';
import { bodyErrorOf, clientErrorOf, errorFields, safeMessage } from '@careconnect/platform';
import { AuthGuard, AuthUser, Roles } from './auth';
import * as content from './content';
import { log } from './log';

/** Maps errors to HTTP. Unknown errors become opaque 500s, and what an admin typed is never echoed. */
@Catch()
export class ContentErrorFilter implements ExceptionFilter {
  catch(e: unknown, host: ArgumentsHost) {
    const res = host.switchToHttp().getResponse();
    if (e instanceof content.ContentError) return void res.status(e.status).json({ code: e.code, message: e.message });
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

/** What the app shows. Any signed-in person may read it; only active, in-date items are ever returned. */
@Controller('v1/content')
@UseGuards(AuthGuard)
export class ContentController {
  @Get('banners')
  @Roles('patient', 'doctor', 'admin')
  async banners() {
    return { banners: await content.shownBanners() };
  }

  @Get('notices')
  @Roles('patient', 'doctor', 'admin')
  async notices() {
    return { notices: await content.shownNotices() };
  }

  @Get('options')
  @Roles('admin')
  options() {
    return { themes: content.THEMES, icons: content.ICONS, routes: content.ROUTES, noticeKinds: content.NOTICE_KINDS };
  }

  // ---- admin: slides
  @Get('admin/banners')
  @Roles('admin')
  async adminBanners() {
    return { banners: await content.adminBanners() };
  }

  @Post('admin/banners')
  @Roles('admin')
  async createBanner(@Req() req: Me, @Body() body: unknown, @Res({ passthrough: true }) res: Res) {
    const { banner, created } = await content.createBanner(req.user.id, body);
    res.status(created ? 201 : 200);
    if (created) log.info('slide created', { id: banner.id, by: req.user.id });
    return banner;
  }

  @Put('admin/banners-order')
  @Roles('admin')
  async order(@Req() req: Me, @Body() body: unknown) {
    return { banners: await content.orderBanners(req.user.id, body) };
  }

  @Put('admin/banners/:id')
  @Roles('admin')
  async updateBanner(@Req() req: Me, @Param('id') id: string, @Body() body: unknown) {
    const b = await content.updateBanner(req.user.id, id, body);
    log.info('slide updated', { id: b.id, by: req.user.id });
    return b;
  }

  @Delete('admin/banners/:id')
  @Roles('admin')
  @HttpCode(204)
  async deleteBanner(@Req() req: Me, @Param('id') id: string) {
    await content.deleteBanner(id);
    log.info('slide deleted', { id, by: req.user.id });
  }

  // ---- admin: notices
  @Get('admin/notices')
  @Roles('admin')
  async adminNotices() {
    return { notices: await content.adminNotices() };
  }

  @Post('admin/notices')
  @Roles('admin')
  async createNotice(@Req() req: Me, @Body() body: unknown, @Res({ passthrough: true }) res: Res) {
    const { notice, created } = await content.createNotice(req.user.id, body);
    res.status(created ? 201 : 200);
    if (created) log.info('notice created', { id: notice.id, by: req.user.id });
    return notice;
  }

  @Put('admin/notices/:id')
  @Roles('admin')
  async updateNotice(@Req() req: Me, @Param('id') id: string, @Body() body: unknown) {
    const n = await content.updateNotice(req.user.id, id, body);
    log.info('notice updated', { id: n.id, by: req.user.id });
    return n;
  }

  @Delete('admin/notices/:id')
  @Roles('admin')
  @HttpCode(204)
  async deleteNotice(@Req() req: Me, @Param('id') id: string) {
    await content.deleteNotice(id);
    log.info('notice deleted', { id, by: req.user.id });
  }
}
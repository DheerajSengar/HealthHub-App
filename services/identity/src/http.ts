import 'reflect-metadata';
import {
  ArgumentsHost,
  Body,
  CanActivate,
  Catch,
  Controller,
  Delete,
  ExceptionFilter,
  ExecutionContext,
  Get,
  Header,
  HttpCode,
  HttpException,
  Inject,
  Injectable,
  Module,
  Post,
  Put,
  Param,
  Req,
  Res,
  SetMetadata,
  UseGuards,
} from '@nestjs/common';
import { NestFactory, Reflector } from '@nestjs/core';
import { AuthError, ConflictError, ForbiddenError, NotFoundError, RateLimitError, ValidationError } from './errors';
import { ProfileService } from './profile';
import { Role, TokenService } from './tokens';
import { UserService } from './users';

export interface Services {
  users: UserService;
  tokens: TokenService;
  profile: ProfileService;
}
const SERVICES = 'SERVICES';

const Roles = (...roles: Role[]) => SetMetadata('roles', roles);

interface ResponseLike {
  status(code: number): unknown;
}

interface AuthedRequest {
  ip?: string;
  headers: Record<string, string | undefined>;
  user?: { id: string; roles: Role[] };
}

@Injectable()
class AuthGuard implements CanActivate {
  // Explicit @Inject: tsx/esbuild does not emit decorator metadata, so implicit type-based injection fails in dev/tests.
  constructor(@Inject(SERVICES) private readonly s: Services, @Inject(Reflector) private readonly reflector: Reflector) {}

  async canActivate(ctx: ExecutionContext): Promise<boolean> {
    const req = ctx.switchToHttp().getRequest<AuthedRequest>();
    const header = req.headers['authorization'];
    if (!header?.startsWith('Bearer ')) throw new AuthError();
    try {
      const claims = await this.s.tokens.verifyAccess(header.slice(7));
      req.user = { id: claims.sub, roles: claims.roles };
    } catch {
      throw new AuthError(); // expired, wrong signature, wrong issuer/audience: all look the same
    }
    const required = this.reflector.get<Role[] | undefined>('roles', ctx.getHandler());
    if (required?.length && !required.some((r) => req.user!.roles.includes(r))) throw new ForbiddenError('Insufficient role');
    return true;
  }
}

@Catch()
class ErrorFilter implements ExceptionFilter {
  catch(e: unknown, host: ArgumentsHost) {
    const res = host.switchToHttp().getResponse();
    let status = 500;
    let code = 'INTERNAL';
    let message = 'Something went wrong';
    if (e instanceof AuthError) [status, code, message] = [401, 'INVALID_CREDENTIALS', 'Invalid credentials'];
    else if (e instanceof ValidationError) [status, code, message] = [400, 'VALIDATION', e.message];
    else if (e instanceof ConflictError) [status, code, message] = [409, 'CONFLICT', e.message];
    else if (e instanceof ForbiddenError) [status, code, message] = [403, 'FORBIDDEN', e.message];
    else if (e instanceof NotFoundError) [status, code, message] = [404, 'NOT_FOUND', e.message];
    else if (e instanceof RateLimitError) {
      [status, code, message] = [429, 'RATE_LIMITED', 'Too many attempts, try again later'];
      res.set('Retry-After', String(e.retryAfterSec));
    } else if (e instanceof HttpException) [status, code, message] = [e.getStatus(), 'HTTP_' + e.getStatus(), e.message];
    else console.error(e);
    res.set('Cache-Control', 'no-store');
    res.status(status).json({ code, message });
  }
}

@Controller()
class IdentityController {
  constructor(@Inject(SERVICES) private readonly s: Services) {}

  /** Other services verify tokens against these public keys; no secret is shared. */
  @Get('.well-known/jwks.json')
  @Header('Cache-Control', 'public, max-age=300')
  jwks() {
    return this.s.tokens.jwks();
  }

  @Get('healthz')
  health() {
    return { ok: true };
  }

  @Post('v1/auth/register')
  @HttpCode(201)
  @Header('Cache-Control', 'no-store')
  register(@Body() body: Record<string, unknown>) {
    // Any "role" field in the body is ignored on purpose.
    return this.s.users.register(body?.email, body?.password, body?.name);
  }

  @Post('v1/auth/login')
  @HttpCode(200)
  @Header('Cache-Control', 'no-store')
  login(@Body() body: Record<string, unknown>, @Req() req: AuthedRequest) {
    return this.s.users.login(body?.email, body?.password, req.ip ?? 'unknown');
  }

  @Post('v1/auth/refresh')
  @HttpCode(200)
  @Header('Cache-Control', 'no-store')
  refresh(@Body() body: Record<string, unknown>) {
    return this.s.users.refreshSession(body?.refreshToken);
  }

  @Post('v1/auth/logout')
  @HttpCode(204)
  async logout(@Body() body: Record<string, unknown>) {
    await this.s.users.logout(body?.refreshToken);
  }

  @Get('v1/me')
  @UseGuards(AuthGuard)
  @Header('Cache-Control', 'no-store')
  me(@Req() req: AuthedRequest) {
    return this.s.users.me(req.user!.id);
  }

  // ----- profile, family members, addresses: always the caller's own (the id comes from the token, never the URL) -----

  @Get('v1/me/profile')
  @UseGuards(AuthGuard)
  @Header('Cache-Control', 'no-store')
  profile(@Req() req: AuthedRequest) {
    return this.s.profile.getProfile(req.user!.id);
  }

  @Put('v1/me/profile')
  @UseGuards(AuthGuard)
  @Header('Cache-Control', 'no-store')
  updateProfile(@Req() req: AuthedRequest, @Body() body: Record<string, unknown>) {
    return this.s.profile.updateProfile(req.user!.id, body);
  }

  @Get('v1/me/members')
  @UseGuards(AuthGuard)
  @Header('Cache-Control', 'no-store')
  async members(@Req() req: AuthedRequest) {
    return { members: await this.s.profile.listMembers(req.user!.id) };
  }

  @Post('v1/me/members')
  @UseGuards(AuthGuard)
  @Header('Cache-Control', 'no-store')
  async addMember(@Req() req: AuthedRequest, @Body() body: Record<string, unknown>, @Res({ passthrough: true }) res: ResponseLike) {
    const { member, created } = await this.s.profile.createMember(req.user!.id, body);
    res.status(created ? 201 : 200);
    return member;
  }

  @Put('v1/me/members/:id')
  @UseGuards(AuthGuard)
  @Header('Cache-Control', 'no-store')
  editMember(@Req() req: AuthedRequest, @Param('id') id: string, @Body() body: Record<string, unknown>) {
    return this.s.profile.updateMember(req.user!.id, id, body);
  }

  @Delete('v1/me/members/:id')
  @UseGuards(AuthGuard)
  @HttpCode(204)
  async removeMember(@Req() req: AuthedRequest, @Param('id') id: string) {
    await this.s.profile.deleteMember(req.user!.id, id);
  }

  @Get('v1/me/addresses')
  @UseGuards(AuthGuard)
  @Header('Cache-Control', 'no-store')
  async addresses(@Req() req: AuthedRequest) {
    return { addresses: await this.s.profile.listAddresses(req.user!.id) };
  }

  @Post('v1/me/addresses')
  @UseGuards(AuthGuard)
  @Header('Cache-Control', 'no-store')
  async addAddress(@Req() req: AuthedRequest, @Body() body: Record<string, unknown>, @Res({ passthrough: true }) res: ResponseLike) {
    const { address, created } = await this.s.profile.createAddress(req.user!.id, body);
    res.status(created ? 201 : 200);
    return address;
  }

  @Put('v1/me/addresses/:id')
  @UseGuards(AuthGuard)
  @Header('Cache-Control', 'no-store')
  editAddress(@Req() req: AuthedRequest, @Param('id') id: string, @Body() body: Record<string, unknown>) {
    return this.s.profile.updateAddress(req.user!.id, id, body);
  }

  @Post('v1/me/addresses/:id/default')
  @UseGuards(AuthGuard)
  @HttpCode(200)
  @Header('Cache-Control', 'no-store')
  makeDefaultAddress(@Req() req: AuthedRequest, @Param('id') id: string) {
    return this.s.profile.setDefaultAddress(req.user!.id, id);
  }

  @Delete('v1/me/addresses/:id')
  @UseGuards(AuthGuard)
  @HttpCode(204)
  async removeAddress(@Req() req: AuthedRequest, @Param('id') id: string) {
    await this.s.profile.deleteAddress(req.user!.id, id);
  }

  @Post('v1/admin/users')
  @HttpCode(201)
  @UseGuards(AuthGuard)
  @Roles('admin')
  adminCreate(@Body() body: Record<string, unknown>) {
    return this.s.users.adminCreate(body?.email, body?.password, body?.name, body?.roles);
  }

  @Put('v1/admin/users/:id/status')
  @HttpCode(204)
  @UseGuards(AuthGuard)
  @Roles('admin')
  async setStatus(@Param('id') id: string, @Body() body: Record<string, unknown>) {
    if (body?.status !== 'active' && body?.status !== 'disabled') throw new ValidationError('status must be active or disabled');
    await this.s.users.setStatus(id, body.status);
  }
}

export async function createApp(services: Services) {
  @Module({
    controllers: [IdentityController],
    providers: [{ provide: SERVICES, useValue: services }, AuthGuard],
  })
  class IdentityModule {}

  const app = await NestFactory.create(IdentityModule, { logger: ['error', 'warn'] });
  app.useGlobalFilters(new ErrorFilter());
  app.getHttpAdapter().getInstance().disable('x-powered-by');

  // CORS: explicit allow-list; in non-production, any localhost port (Flutter web dev server picks random ports).
  const allowed = (process.env.CORS_ORIGINS ?? '').split(',').map((s) => s.trim()).filter(Boolean);
  const dev = process.env.NODE_ENV !== 'production';
  app.enableCors({
    origin: (origin, cb) => cb(null, !origin || allowed.includes(origin) || (dev && /^http:\/\/localhost:\d+$/.test(origin))),
    methods: ['GET', 'POST', 'PUT', 'DELETE'],
    allowedHeaders: ['Content-Type', 'Authorization'],
  });
  return app;
}

import { CanActivate, ExecutionContext, Inject, Injectable, SetMetadata, UnauthorizedException, ForbiddenException } from '@nestjs/common';
import { Reflector } from '@nestjs/core';
import { AuthFailure, AuthUser, Role, authConfigFromEnv, createTokenVerifier } from '@careconnect/platform';

export type { AuthUser, Role };

export const Roles = (...roles: Role[]) => SetMetadata('roles', roles);

// Same library, same rules as Scheduling and Identity: signature, expiry, issuer AND audience, against Identity's published keys.
const verifier = createTokenVerifier(authConfigFromEnv());

@Injectable()
export class AuthGuard implements CanActivate {
  // Explicit @Inject: tsx/esbuild does not emit decorator metadata, so implicit type-based injection fails in dev.
  constructor(@Inject(Reflector) private readonly reflector: Reflector) {}

  async canActivate(ctx: ExecutionContext): Promise<boolean> {
    const req = ctx.switchToHttp().getRequest();
    let user: AuthUser;
    try {
      user = await verifier.fromHeader(req.headers['authorization']);
    } catch (e) {
      if (e instanceof AuthFailure) throw new UnauthorizedException();
      throw e;
    }
    const required = this.reflector.get<Role[] | undefined>('roles', ctx.getHandler());
    if (required?.length && !required.some((r) => user.roles.includes(r))) throw new ForbiddenException();

    req.user = user;
    return true;
  }
}

import { CanActivate, ExecutionContext, Inject, Injectable, SetMetadata, UnauthorizedException, ForbiddenException } from '@nestjs/common';
import { Reflector } from '@nestjs/core';
import { createRemoteJWKSet, jwtVerify } from 'jose';
import { config } from './infra';

export type Role = 'patient' | 'doctor' | 'admin';
export interface AuthUser {
  id: string;
  roles: Role[];
}

export const Roles = (...roles: Role[]) => SetMetadata('roles', roles);

const jwks = createRemoteJWKSet(new URL(config.jwksUrl));

// Same verification as Scheduling (tokens are checked against Identity's published keys; no shared secret).
// Duplicated on purpose for now; it belongs in a shared service-kit library once a fourth service needs it.
@Injectable()
export class AuthGuard implements CanActivate {
  // Explicit @Inject: tsx/esbuild does not emit decorator metadata, so implicit type-based injection fails in dev.
  constructor(@Inject(Reflector) private readonly reflector: Reflector) {}

  async canActivate(ctx: ExecutionContext): Promise<boolean> {
    const req = ctx.switchToHttp().getRequest();
    const header: string | undefined = req.headers['authorization'];
    if (!header?.startsWith('Bearer ')) throw new UnauthorizedException();

    let payload: Record<string, any>;
    try {
      ({ payload } = await jwtVerify(header.slice(7), jwks, process.env.JWT_ISSUER ? { issuer: process.env.JWT_ISSUER } : {}));
    } catch {
      throw new UnauthorizedException();
    }
    if (!payload.sub) throw new UnauthorizedException();

    const roles = ((payload.realm_access?.roles as string[]) ?? []).filter((r): r is Role => ['patient', 'doctor', 'admin'].includes(r));
    const required = this.reflector.get<Role[] | undefined>('roles', ctx.getHandler());
    if (required?.length && !required.some((r) => roles.includes(r))) throw new ForbiddenException();

    req.user = { id: payload.sub, roles } satisfies AuthUser;
    return true;
  }
}

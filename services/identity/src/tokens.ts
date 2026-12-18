import { createHash, randomBytes, randomUUID } from 'node:crypto';
import { jwtVerify, SignJWT } from 'jose';
import { SigningKey } from './keys';

export type Role = 'patient' | 'doctor' | 'admin';
export const ALL_ROLES: readonly Role[] = ['patient', 'doctor', 'admin'];

export const ACCESS_TTL_SEC = 15 * 60;
export const REFRESH_TTL_MS = 30 * 24 * 60 * 60 * 1000;
export const AUDIENCE = 'careconnect';

export interface AccessClaims {
  sub: string;
  roles: Role[];
}

export class TokenService {
  constructor(private readonly key: SigningKey, public readonly issuer: string) {}

  /** Claim layout (`realm_access.roles`) matches what the Scheduling service's guard reads. */
  signAccess(userId: string, roles: Role[], ttlSec: number = ACCESS_TTL_SEC): Promise<string> {
    return new SignJWT({ realm_access: { roles } })
      .setProtectedHeader({ alg: 'RS256', kid: this.key.kid, typ: 'JWT' })
      .setSubject(userId)
      .setIssuer(this.issuer)
      .setAudience(AUDIENCE)
      .setJti(randomUUID())
      .setIssuedAt()
      .setExpirationTime(Math.floor(Date.now() / 1000) + ttlSec)
      .sign(this.key.privateKey);
  }

  async verifyAccess(token: string): Promise<AccessClaims> {
    const { payload } = await jwtVerify(token, this.key.publicKey, {
      issuer: this.issuer,
      audience: AUDIENCE,
      algorithms: ['RS256'],
    });
    if (!payload.sub) throw new Error('missing sub');
    const roles = ((payload.realm_access as { roles?: string[] } | undefined)?.roles ?? []).filter((r): r is Role =>
      (ALL_ROLES as readonly string[]).includes(r),
    );
    return { sub: payload.sub, roles };
  }

  jwks() {
    return { keys: [this.key.publicJwk] };
  }
}

/** Refresh tokens are opaque random values; only their SHA-256 is stored, so a DB leak yields no usable tokens. */
export function newRefreshToken(): { token: string; hash: string } {
  const token = randomBytes(32).toString('base64url');
  return { token, hash: hashRefreshToken(token) };
}

export function hashRefreshToken(token: string): string {
  return createHash('sha256').update(token).digest('hex');
}

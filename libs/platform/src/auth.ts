import { createRemoteJWKSet, jwtVerify, JWTVerifyGetKey } from 'jose';

export type Role = 'patient' | 'doctor' | 'admin';
export const ALL_ROLES: readonly Role[] = ['patient', 'doctor', 'admin'];

/** Every access token Identity issues is for this audience. A token for anything else is not for us. */
export const AUDIENCE = 'careconnect';

export interface AuthUser {
  id: string;
  roles: Role[];
}

/** Anything wrong with a token: expired, forged, for another audience or issuer, malformed... They all look the same to callers. */
export class AuthFailure extends Error {}

export interface VerifierOptions {
  jwksUrl: string;
  issuer: string;
  audience?: string;
  /** Tests pass a local key set instead of fetching one over the network. */
  keys?: JWTVerifyGetKey;
}

export interface TokenVerifier {
  verify(token: string): Promise<AuthUser>;
  /** Reads an `Authorization: Bearer ...` header. */
  fromHeader(header: string | undefined): Promise<AuthUser>;
}

/**
 * Verifies Identity's access tokens with its PUBLISHED keys (no shared secret): signature, RS256 only, expiry,
 * issuer AND audience are all required to match. Issuer and audience are never optional: a signed token that was
 * minted for some other service or environment must not open this one.
 */
export function createTokenVerifier(o: VerifierOptions): TokenVerifier {
  if (!o.issuer) throw new Error('a token verifier needs an issuer');
  const keys = o.keys ?? createRemoteJWKSet(new URL(o.jwksUrl));
  const audience = o.audience ?? AUDIENCE;

  async function verify(token: string): Promise<AuthUser> {
    try {
      const { payload } = await jwtVerify(token, keys, { issuer: o.issuer, audience, algorithms: ['RS256'] });
      if (typeof payload.sub !== 'string' || payload.sub.length === 0) throw new Error('missing subject');
      const raw = (payload.realm_access as { roles?: unknown } | undefined)?.roles;
      const roles = (Array.isArray(raw) ? raw : []).filter((r): r is Role => (ALL_ROLES as readonly unknown[]).includes(r));
      return { id: payload.sub, roles };
    } catch {
      throw new AuthFailure('invalid token');
    }
  }

  return {
    verify,
    async fromHeader(header) {
      if (typeof header !== 'string' || !header.startsWith('Bearer ')) throw new AuthFailure('no bearer token');
      return verify(header.slice(7).trim());
    },
  };
}

export interface AuthConfig {
  jwksUrl: string;
  issuer: string;
}

/**
 * Where to find Identity and what to call it. In production both MUST be set explicitly (a service that silently
 * trusted a default issuer could be pointed at the wrong environment); in development they default to the local stack.
 */
export function authConfigFromEnv(env: NodeJS.ProcessEnv = process.env): AuthConfig {
  const production = env.NODE_ENV === 'production';
  if (production && (!env.JWT_ISSUER || !env.JWKS_URL)) {
    throw new Error('JWT_ISSUER and JWKS_URL are required in production');
  }
  return {
    issuer: env.JWT_ISSUER || 'http://localhost:3002',
    jwksUrl: env.JWKS_URL || 'http://localhost:3002/.well-known/jwks.json',
  };
}

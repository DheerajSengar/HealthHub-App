import { createPrivateKey, createPublicKey, generateKeyPairSync, JsonWebKey, KeyObject } from 'node:crypto';
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { calculateJwkThumbprint, JWK } from 'jose';

export interface SigningKey {
  privateKey: KeyObject;
  publicKey: KeyObject;
  publicJwk: JsonWebKey & { kid: string; alg: 'RS256'; use: 'sig' };
  kid: string;
}

export async function toSigningKey(privateKey: KeyObject): Promise<SigningKey> {
  const publicKey = createPublicKey(privateKey);
  const jwk = publicKey.export({ format: 'jwk' });
  const kid = await calculateJwkThumbprint(jwk as JWK);
  return { privateKey, publicKey, kid, publicJwk: { ...jwk, kid, alg: 'RS256', use: 'sig' } };
}

export async function generateSigningKey(): Promise<SigningKey> {
  const { privateKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
  return toSigningKey(privateKey);
}

/**
 * Production: set IDENTITY_PRIVATE_KEY_PEM (PKCS#8) from a secret manager.
 * Development: a key is generated once and stored in .dev-keys/ (git-ignored) so tokens survive restarts.
 */
export async function loadSigningKey(): Promise<SigningKey> {
  const pem = process.env.IDENTITY_PRIVATE_KEY_PEM;
  if (pem) return toSigningKey(createPrivateKey(pem.replace(/\\n/g, '\n')));

  if (process.env.NODE_ENV === 'production') {
    throw new Error('IDENTITY_PRIVATE_KEY_PEM is required in production');
  }
  const dir = join(process.cwd(), '.dev-keys');
  const file = join(dir, 'private.pem');
  if (existsSync(file)) return toSigningKey(createPrivateKey(readFileSync(file)));

  console.warn('[identity] generating a DEV signing key in .dev-keys/ (never use it in production)');
  const { privateKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
  mkdirSync(dir, { recursive: true });
  writeFileSync(file, privateKey.export({ format: 'pem', type: 'pkcs8' }), { mode: 0o600 });
  return toSigningKey(privateKey);
}

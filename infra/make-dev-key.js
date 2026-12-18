// DEV ONLY. Creates infra/.env with a throwaway RSA signing key for the Identity container, so that
// `docker compose --profile full up` can start it. infra/.env is git-ignored. Never reuse this key anywhere real.
//   node infra/make-dev-key.js
const { generateKeyPairSync } = require('node:crypto');
const { existsSync, readFileSync, writeFileSync } = require('node:fs');
const { join } = require('node:path');

const file = join(__dirname, '.env');
if (existsSync(file) && readFileSync(file, 'utf8').includes('IDENTITY_PRIVATE_KEY_PEM=')) {
  console.log('infra/.env already has IDENTITY_PRIVATE_KEY_PEM: leaving it as it is.');
  process.exit(0);
}

const { privateKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
const pem = privateKey.export({ format: 'pem', type: 'pkcs8' }).toString().trim().replace(/\r?\n/g, '\\n');
const existing = existsSync(file) ? readFileSync(file, 'utf8').replace(/\s*$/, '\n') : '';
writeFileSync(file, `${existing}IDENTITY_PRIVATE_KEY_PEM="${pem}"\n`, { mode: 0o600 });
console.log('Wrote a throwaway dev signing key to infra/.env (git-ignored).');

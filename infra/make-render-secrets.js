// Creates the secret values Render asks for, in infra/.env.render (git-ignored). Run once:
//   node infra/make-render-secrets.js
// Keep the file private. It is never printed, so it does not end up in a terminal log.
const { generateKeyPairSync, randomBytes } = require('node:crypto');
const { existsSync, writeFileSync } = require('node:fs');
const { join } = require('node:path');

const file = join(__dirname, '.env.render');
if (existsSync(file)) {
  console.log('infra/.env.render already exists: leaving it as it is.');
  process.exit(0);
}

const { privateKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
const pem = privateKey.export({ format: 'pem', type: 'pkcs8' }).toString().trim().replace(/\r?\n/g, '\\n');
const password = () => `${randomBytes(15).toString('base64url')}!a7`;

writeFileSync(
  file,
  [
    '# Paste these into Render when it asks. Never commit or share this file.',
    `IDENTITY_PRIVATE_KEY_PEM=${pem}`,
    'ADMIN_EMAIL=admin@healthhub.demo',
    `ADMIN_PASSWORD=${password()}`,
    '# Password for the demo doctors that infra/seed-render.js creates.',
    `DEMO_PASSWORD=${password()}`,
    '',
  ].join('\n'),
  { mode: 0o600 },
);
console.log('Wrote infra/.env.render');

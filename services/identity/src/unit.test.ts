import { test } from 'node:test';
import assert from 'node:assert/strict';
import { hashPassword, verifyPassword } from './passwords';
import { RateLimiter } from './rate-limiter';
import { RateLimitError } from './errors';
import { hashRefreshToken, newRefreshToken } from './tokens';
import { validateEmail, validateName, validatePassword } from './users';

test('password hash verifies, and a wrong password does not', async () => {
  const h = await hashPassword('correct horse battery');
  assert.ok(h.startsWith('scrypt$'));
  assert.equal(await verifyPassword('correct horse battery', h), true);
  assert.equal(await verifyPassword('correct horse batterz', h), false);
});

test('same password hashes differently (random salt) and plaintext is not in the hash', async () => {
  const [a, b] = await Promise.all([hashPassword('same-password-1'), hashPassword('same-password-1')]);
  assert.notEqual(a, b);
  assert.ok(!a.includes('same-password-1'));
});

test('malformed stored hashes are rejected, not thrown', async () => {
  for (const bad of ['', 'plain', 'scrypt$x$y$z$a$b', 'bcrypt$1$2$3$4$5', 'scrypt$32768$8$1$AAAA$AAAA']) {
    assert.equal(await verifyPassword('whatever-long-pw', bad), false);
  }
});

test('unicode-equivalent passwords match (NFKC normalisation)', async () => {
  const h = await hashPassword('café-password'); // precomposed é
  assert.equal(await verifyPassword('café-password', h), true); // e + combining accent
});

test('refresh tokens are random and stored only as a hash', () => {
  const a = newRefreshToken();
  const b = newRefreshToken();
  assert.notEqual(a.token, b.token);
  assert.equal(a.hash, hashRefreshToken(a.token));
  assert.notEqual(a.hash, a.token);
  assert.ok(a.token.length >= 43);
});

test('rate limiter blocks after max failures and recovers after the window', () => {
  let t = 1_000_000;
  const rl = new RateLimiter(3, 60_000, () => t);
  for (let i = 0; i < 3; i++) {
    rl.check('k');
    rl.fail('k');
  }
  assert.throws(() => rl.check('k'), RateLimitError);
  rl.check('other'); // independent keys
  t += 60_001;
  rl.check('k');
});

test('a successful login resets the counter', () => {
  const rl = new RateLimiter(2, 60_000);
  rl.fail('k');
  rl.reset('k');
  rl.fail('k');
  rl.check('k');
});

test('input validation', () => {
  assert.equal(validateEmail('  Asha@Example.COM '), 'asha@example.com');
  assert.throws(() => validateEmail('nope'));
  assert.throws(() => validateEmail(42));
  assert.throws(() => validatePassword('short'));
  assert.throws(() => validatePassword('x'.repeat(129)));
  assert.equal(validatePassword('long-enough-pw'), 'long-enough-pw');
  assert.throws(() => validateName('   '));
  assert.throws(() => validateName('n'.repeat(101)));
});

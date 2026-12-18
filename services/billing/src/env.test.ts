import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { loadLocalEnv } from './env';

test('settings file: its values are loaded, but a variable that is already set always wins', () => {
  const dir = mkdtempSync(join(tmpdir(), 'cc-env-'));
  const file = join(dir, '.env');
  writeFileSync(file, 'CC_ENV_TEST_FROM_FILE=file-value\nCC_ENV_TEST_ALREADY_SET=file-value\n');
  process.env.CC_ENV_TEST_ALREADY_SET = 'real-environment';
  delete process.env.CC_ENV_TEST_FROM_FILE;
  try {
    assert.equal(loadLocalEnv(file), file);
    assert.equal(process.env.CC_ENV_TEST_FROM_FILE, 'file-value');
    assert.equal(process.env.CC_ENV_TEST_ALREADY_SET, 'real-environment', 'the real environment must beat the file');
  } finally {
    delete process.env.CC_ENV_TEST_FROM_FILE;
    delete process.env.CC_ENV_TEST_ALREADY_SET;
    rmSync(dir, { recursive: true, force: true });
  }
});

test('no settings file is fine: nothing is loaded and nothing fails', () => {
  assert.equal(loadLocalEnv(join(tmpdir(), 'cc-definitely-missing', '.env')), null);
});
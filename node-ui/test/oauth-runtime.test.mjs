import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import { prepareOAuthRuntime, verifyOAuthRuntime } from '../lib/oauth-runtime.mjs';

const mock = fileURLToPath(new URL('../../tests/mock-oauth-accounts.mjs', import.meta.url));
const { DatabaseSync } = await import('node:sqlite').catch(() => ({}));
const skip = DatabaseSync ? false : 'The OAuth runtime requires Node.js 22.13+ with SQLite.';

async function fixture(t, changes = {}) {
  const cwd = await fs.mkdtemp(path.join(os.tmpdir(), 'terra-oauth-runtime-'));
  t.after(() => fs.rm(cwd, { force: true, recursive: true }));
  const executable = path.join(cwd, 'opencode.cmd');
  const source = path.join(cwd, 'source.db');
  const flags = Object.entries(changes).map(([name, value]) => `set "${name}=${value}"`);
  await fs.writeFile(executable, ['@echo off', `set "TERRA_MOCK_SOURCE_DB=${source}"`, ...flags, `node --no-warnings "${mock}" %*`, ''].join('\r\n'));
  return { executable, cwd, configPath: path.join(cwd, 'config.json'), projectId: 'demo', provider: 'openai', credentialId: 'mock-oauth', source };
}

function rows(filename) {
  const db = new DatabaseSync(filename, { readOnly: true });
  try { return db.prepare('SELECT id, active FROM credential ORDER BY id').all().map(row => [row.id, row.active]); }
  finally { db.close(); }
}

test('isolates and activates the exact OAuth credential without modifying the source', { skip }, async t => {
  const options = await fixture(t);
  const db = await prepareOAuthRuntime(options);
  assert.deepEqual(rows(db), [['mock-oauth', 1]]);
  assert.deepEqual(rows(options.source), [['mock-key', 1], ['mock-oauth', 0], ['mock-oauth-other', 0]]);
  assert.equal(await prepareOAuthRuntime(options), db);
  assert.deepEqual(rows(db), [['mock-oauth', 1]]);
  await verifyOAuthRuntime({ ...options, db });
  assert.ok(!(await fs.readdir(path.dirname(db))).some(name => name.startsWith('oauth-transfer-')));
  const changed = new DatabaseSync(db);
  try { changed.prepare('UPDATE credential SET active = 0').run(); }
  finally { changed.close(); }
  await assert.rejects(verifyOAuthRuntime({ ...options, db }), /sole active/);
});

test('rejects credentials that are missing, have the wrong method, or could compete with OAuth', { skip }, async t => {
  const options = await fixture(t);
  await assert.rejects(prepareOAuthRuntime({ ...options, credentialId: 'deleted-account' }), /selected OAuth credential/);
  await assert.rejects(prepareOAuthRuntime({ ...options, credentialId: 'mock-key' }), /selected OAuth credential/);
  const ambient = await fixture(t, { TERRA_MOCK_AMBIENT_CONNECTION: 1 });
  await assert.rejects(prepareOAuthRuntime(ambient), /only available connection/);
});

test('rejects a successful switch command without a verified selection or with the wrong database', { skip }, async t => {
  const noop = await fixture(t, { TERRA_MOCK_OAUTH_SWITCH_NOOP: 1 });
  await assert.rejects(prepareOAuthRuntime(noop), /sole active/);
  const wrongDb = await fixture(t, { TERRA_MOCK_WRONG_OAUTH_DB: 1 });
  await assert.rejects(prepareOAuthRuntime(wrongDb), /confirm the OAuth-only database/);
});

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

test('preserves the selected OAuth refresh on restart and respects a newer source login', { skip }, async t => {
  const options = await fixture(t);
  const db = await prepareOAuthRuntime(options);
  const source = new DatabaseSync(options.source);
  const runtime = new DatabaseSync(db);
  const updateLogin = (connection, expires, updated) => connection.prepare(`
    UPDATE credential SET value = json_set(value, '$.expires', ?), time_updated = ? WHERE id = 'mock-oauth'
  `).run(expires, updated);
  const login = connection => ({ ...connection.prepare(`
    SELECT json_extract(value, '$.expires') AS expires, time_updated AS updated FROM credential WHERE id = 'mock-oauth'
  `).get() });
  try {
    updateLogin(source, 1000, 100);
    updateLogin(runtime, 2000, 200);

    assert.equal(await prepareOAuthRuntime(options), db);
    assert.deepEqual(login(runtime), { expires: 2000, updated: 200 });
    assert.deepEqual(login(source), { expires: 1000, updated: 100 });
    assert.deepEqual(rows(db), [['mock-oauth', 1]]);

    updateLogin(source, 1500, 300);
    await prepareOAuthRuntime(options);
    assert.deepEqual(login(runtime), { expires: 1500, updated: 300 });

    updateLogin(runtime, 4000, 400);
    source.prepare("UPDATE credential SET time_created = 250 WHERE id = 'mock-oauth'").run();
    await prepareOAuthRuntime(options);
    assert.deepEqual(login(runtime), { expires: 1500, updated: 300 });

    source.prepare("DELETE FROM credential WHERE id = 'mock-oauth'").run();
    await assert.rejects(prepareOAuthRuntime(options), /selected OAuth credential/);
  } finally {
    source.close();
    runtime.close();
  }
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

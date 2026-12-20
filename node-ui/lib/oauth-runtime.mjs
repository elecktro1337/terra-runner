import crypto from 'node:crypto';
import fs from 'node:fs/promises';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { projectAuthStorePath, projectManagedStoreId, readOpenCodeAuthAccounts, readOpenCodeCommand } from './project-auth-stores.mjs';

function oauthEnvironment(db) {
  return {
    OPENCODE_DB: db,
    OPENCODE_SERVER: undefined,
    OPENCODE_SERVER_URL: undefined,
    OPENAI_API_KEY: undefined,
    OPENCODE_API_KEY: undefined
  };
}

function selectedOAuth(account, provider, credentialId) {
  return account?.provider === provider && account?.credentialId === credentialId &&
    account?.connectionType === 'credential' && account?.authMethod === 'oauth';
}

async function openCredentialMetadata(db, readOnly) {
  let sqlite;
  try { sqlite = await import('node:sqlite'); }
  catch { throw new Error('OAuth verification requires Node.js 22.13 or later with SQLite support.'); }
  // Open the file only after OpenCode creates it.
  const filename = await fs.realpath(db);
  return new sqlite.DatabaseSync(filename, { readOnly });
}

async function copySelectedOAuth(sourceDb, targetDb, provider, credentialId) {
  const source = await fs.realpath(sourceDb);
  const target = await fs.realpath(targetDb);
  if (source === target) throw new Error('The OAuth runtime database must be separate from the source.');
  const sourceUri = pathToFileURL(source);
  sourceUri.searchParams.set('mode', 'ro');
  const connection = await openCredentialMetadata(target, false);
  try {
    connection.prepare('ATTACH DATABASE ? AS oauth_source').run(sourceUri.href);
    connection.exec('BEGIN');
    const other = connection.prepare('SELECT 1 FROM main.credential WHERE integration_id IS NOT ? OR id IS NOT ? LIMIT 1');
    if (other.get(provider, credentialId)) throw new Error('The private database contains an unexpected credential.');
    // SQLite moves the one OAuth value between databases without returning it
    // to JavaScript. No API key enters the runtime database or a staging file.
    // Keep an OpenCode refresh for the same login when the source has older credentials.
    const copy = connection.prepare(`
      INSERT INTO main.credential
        (id, integration_id, label, value, connector_id, method_id, active, time_created, time_updated)
      SELECT source.id, source.integration_id, source.label, COALESCE(refreshed.value, source.value),
        source.connector_id, source.method_id, 1, source.time_created,
        COALESCE(refreshed.time_updated, source.time_updated)
      FROM oauth_source.credential AS source
      LEFT JOIN main.credential AS refreshed ON refreshed.id = source.id
        AND refreshed.integration_id = source.integration_id
        AND refreshed.connector_id IS source.connector_id AND refreshed.method_id IS source.method_id
        AND refreshed.time_created = source.time_created AND refreshed.time_updated > source.time_updated
        AND json_extract(refreshed.value, '$.type') = 'oauth'
        AND json_type(refreshed.value, '$.expires') IN ('integer', 'real')
        AND json_type(source.value, '$.expires') IN ('integer', 'real')
        AND json_extract(refreshed.value, '$.expires') > json_extract(source.value, '$.expires')
      WHERE source.integration_id = ? AND source.id = ? AND json_extract(source.value, '$.type') = 'oauth'
      ON CONFLICT(id) DO UPDATE SET
        label = excluded.label, value = excluded.value, connector_id = excluded.connector_id,
        method_id = excluded.method_id, active = 1, time_created = excluded.time_created, time_updated = excluded.time_updated
    `);
    if (copy.run(provider, credentialId).changes !== 1) throw new Error('The selected OAuth credential could not be copied.');
    connection.exec('COMMIT');
  } finally { connection.close(); }
}

export async function verifyOAuthRuntime({ executable, cwd, db, provider, credentialId }) {
  const env = oauthEnvironment(db);
  // `debug paths db` resolves process-local paths without starting a server.
  const reportedPath = (await readOpenCodeCommand({ executable, cwd, env, args: ['debug', 'paths', 'db'] })).trim();
  if (!path.isAbsolute(reportedPath) || await fs.realpath(reportedPath) !== await fs.realpath(db)) {
    throw new Error('OpenCode did not confirm the OAuth-only database.');
  }
  const accounts = await readOpenCodeAuthAccounts({ executable, cwd, env, standalone: true });
  if (accounts.length !== 1 || !selectedOAuth(accounts[0], provider, credentialId)) {
    throw new Error('OpenCode did not confirm the selected OAuth credential as the only available connection.');
  }
  const connection = await openCredentialMetadata(db, true);
  try {
    const rows = connection.prepare('SELECT id, integration_id, active FROM credential').all();
    if (rows.length !== 1 || rows[0].id !== credentialId || rows[0].integration_id !== provider || rows[0].active !== 1) {
      throw new Error('The selected OAuth credential is not the sole active OpenCode account.');
    }
  } finally { connection.close(); }
}

export async function prepareOAuthRuntime({ executable, cwd, configPath, projectId, storeId, sourceStoreId, provider, credentialId }) {
  if (!/^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}$/.test(projectId) || !provider || !credentialId) {
    throw new Error('An OAuth profile needs a project, provider, and credential ID.');
  }
  const projectStore = projectAuthStorePath(configPath, storeId || projectManagedStoreId(projectId));
  const sourceDb = sourceStoreId && sourceStoreId !== 'legacy-shared' ? projectAuthStorePath(configPath, sourceStoreId) : undefined;
  if (sourceDb) await fs.access(sourceDb);
  const sourceEnv = oauthEnvironment(sourceDb);
  const sourceAccounts = await readOpenCodeAuthAccounts({ executable, cwd, env: sourceEnv, standalone: true });
  if (sourceAccounts.filter(account => selectedOAuth(account, provider, credentialId)).length !== 1) {
    throw new Error('The selected OAuth credential was not found in standalone OpenCode. Reconnect it or select the correct account.');
  }
  const sourcePath = (await readOpenCodeCommand({ executable, cwd, env: sourceEnv, args: ['debug', 'paths', 'db'] })).trim();
  if (!path.isAbsolute(sourcePath) || (sourceDb && await fs.realpath(sourcePath) !== await fs.realpath(sourceDb))) {
    throw new Error('OpenCode did not confirm the OAuth source database.');
  }
  const identity = crypto.createHash('sha256').update(JSON.stringify([provider, credentialId])).digest('hex').slice(0, 24);
  const directory = path.dirname(projectStore);
  const db = path.join(directory, `oauth-${identity}.db`);
  await fs.mkdir(directory, { recursive: true });
  try {
    if (!(await fs.lstat(db)).isFile()) throw new Error('The OAuth runtime database must be a regular file.');
  } catch (error) { if (error.code !== 'ENOENT') throw error; }
  const targetEnv = oauthEnvironment(db);
  const targetAccounts = await readOpenCodeAuthAccounts({ executable, cwd, env: targetEnv, standalone: true });
  if (targetAccounts.some(account => !selectedOAuth(account, provider, credentialId))) {
    throw new Error('OpenCode did not confirm the selected OAuth credential as the only available connection.');
  }
  await copySelectedOAuth(sourcePath, db, provider, credentialId);
  await readOpenCodeCommand({ executable, cwd, env: targetEnv, args: ['--standalone', 'auth', 'switch', provider, credentialId] });
  await verifyOAuthRuntime({ executable, cwd, db, provider, credentialId });
  return db;
}

async function main() {
  const [action, executable, provider, credentialId, ...paths] = process.argv.slice(2);
  const target = { executable, cwd: process.cwd(), provider, credentialId };
  if (action === 'prepare') {
    const [configPath, projectId, storeId, sourceStoreId] = paths;
    console.log(await prepareOAuthRuntime({ ...target, configPath, projectId, storeId, sourceStoreId }));
  } else if (action === 'verify') {
    await verifyOAuthRuntime({ ...target, db: paths[0] });
  } else { throw new Error('Expected OAuth prepare or verify.'); }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(error => { console.error(error.message); process.exitCode = 1; });
}

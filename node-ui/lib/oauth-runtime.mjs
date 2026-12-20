import crypto from 'node:crypto';
import fs from 'node:fs/promises';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { projectAuthStorePath, projectManagedStoreId, readOpenCodeAuthAccounts, readOpenCodeCommand, streamProviderCredentials } from './project-auth-stores.mjs';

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
  // Open the file only after OpenCode creates it. Read only credential IDs,
  // providers and the active flag. The secret-value column is never selected.
  const filename = await fs.realpath(db);
  return new sqlite.DatabaseSync(filename, { readOnly });
}

async function isolateStagedCredential(db, provider, credentialId) {
  const connection = await openCredentialMetadata(db, false);
  try {
    const selected = connection.prepare('SELECT id FROM credential WHERE integration_id = ? AND id = ?').get(provider, credentialId);
    if (!selected) throw new Error('The selected OAuth credential did not import.');
    // This database was created for this transfer. Removing copied rows here
    // avoids a provider logout, which can revoke the user's original OAuth.
    connection.prepare('DELETE FROM credential WHERE integration_id IS NOT ? OR id IS NOT ?').run(provider, credentialId);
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
  const identity = crypto.createHash('sha256').update(JSON.stringify([provider, credentialId])).digest('hex').slice(0, 24);
  const directory = path.dirname(projectStore);
  const db = path.join(directory, `oauth-${identity}.db`);
  await fs.mkdir(directory, { recursive: true });
  try {
    if (!(await fs.lstat(db)).isFile()) throw new Error('The OAuth runtime database must be a regular file.');
  } catch (error) { if (error.code !== 'ENOENT') throw error; }
  const stagingDirectory = await fs.mkdtemp(path.join(directory, 'oauth-transfer-'));
  const stagedDb = path.join(stagingDirectory, 'opencode.db');
  try {
    const stagingEnv = oauthEnvironment(stagedDb);
    const targetEnv = oauthEnvironment(db);
    await streamProviderCredentials({ executable, cwd, provider, sourceEnv, targetEnv: stagingEnv });
    await isolateStagedCredential(stagedDb, provider, credentialId);
    // Only the chosen OAuth credential can reach the durable runtime DB.
    await streamProviderCredentials({ executable, cwd, provider, sourceEnv: stagingEnv, targetEnv });
    await readOpenCodeCommand({ executable, cwd, env: targetEnv, args: ['--standalone', 'auth', 'switch', provider, credentialId] });
    await verifyOAuthRuntime({ executable, cwd, db, provider, credentialId });
    return db;
  } finally { await fs.rm(stagingDirectory, { recursive: true, force: true }); }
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

// Offline OpenCode auth protocol fixture. It contains only synthetic data.
import { DatabaseSync } from 'node:sqlite';

const args = process.argv.slice(2);
const standalone = args[0] === '--standalone';
const [group, action, provider, credential] = standalone ? args.slice(1) : args;
const source = process.env.TERRA_MOCK_SOURCE_DB;
const filename = process.env.OPENCODE_DB || source;
if (!filename) process.exit(2);

if (!standalone && group === 'debug' && action === 'paths' && provider === 'db') {
  console.log(process.env.TERRA_MOCK_WRONG_OAUTH_DB === '1' ? source : filename);
  process.exit(0);
}
if (!standalone || group !== 'auth') process.exit(2);

const connection = new DatabaseSync(filename);
connection.exec('CREATE TABLE IF NOT EXISTS credential (id TEXT PRIMARY KEY, integration_id TEXT, method TEXT, active INTEGER)');
const add = connection.prepare('INSERT OR REPLACE INTO credential VALUES (?, ?, ?, ?)');
if (filename === source && !connection.prepare('SELECT id FROM credential LIMIT 1').get()) {
  add.run('mock-key', 'openai', 'key', 1);
  add.run('mock-oauth-other', 'openai', 'oauth', 0);
  add.run('mock-oauth', 'openai', 'oauth', 0);
}
const accounts = connection.prepare('SELECT * FROM credential').all();
if (action === 'export') {
  console.log(JSON.stringify(accounts.filter(account => account.integration_id === provider)));
} else if (action === 'import') {
  let input = '';
  for await (const chunk of process.stdin) input += chunk;
  for (const account of JSON.parse(input)) add.run(account.id, account.integration_id, account.method, account.active);
} else if (action === 'switch') {
  if (process.env.TERRA_MOCK_OAUTH_SWITCH_NOOP !== '1') {
    connection.prepare('UPDATE credential SET active = (id = ?) WHERE integration_id = ?').run(credential, provider);
  }
} else if (action === 'list') {
  const connections = accounts.map(account => ({
    type: 'credential', id: account.id,
    method: process.env.TERRA_MOCK_OAUTH_WRONG_METHOD === '1' && account.id === 'mock-oauth' ? 'key' : account.method
  }));
  if (process.env.TERRA_MOCK_AMBIENT_CONNECTION === '1' && filename !== source) {
    connections.push({ type: 'environment', id: 'mock-env', method: 'key' });
  }
  console.log(JSON.stringify([{ id: 'openai', connections }]));
} else { process.exitCode = 2; }
connection.close();

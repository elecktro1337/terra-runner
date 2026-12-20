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
connection.exec(`CREATE TABLE IF NOT EXISTS credential (
  id TEXT PRIMARY KEY, integration_id TEXT, label TEXT, value TEXT, connector_id TEXT, method_id TEXT,
  active INTEGER, time_created INTEGER, time_updated INTEGER
)`);
const add = connection.prepare('INSERT OR REPLACE INTO credential VALUES (?, ?, ?, ?, NULL, NULL, ?, 0, 0)');
if (filename === source && !connection.prepare('SELECT id FROM credential LIMIT 1').get()) {
  add.run('mock-key', 'openai', 'Fixture API key', '{"type":"key"}', 1);
  add.run('mock-oauth-other', 'openai', 'Other fixture OAuth', '{"type":"oauth"}', 0);
  add.run('mock-oauth', 'openai', 'Selected fixture OAuth', '{"type":"oauth"}', 0);
}
if (action === 'switch') {
  const activeId = process.env.TERRA_MOCK_OAUTH_SWITCH_NOOP === '1' ? '' : credential;
  connection.prepare('UPDATE credential SET active = (id = ?) WHERE integration_id = ?').run(activeId, provider);
} else if (action === 'list') {
  const accounts = connection.prepare("SELECT id, json_extract(value, '$.type') AS method FROM credential").all();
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

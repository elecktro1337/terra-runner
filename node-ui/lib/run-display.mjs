import chalk from 'chalk';

export function profileSnapshotSummary(profile = {}, now = Date.now()) {
  if (profile.policy === 'local') return { value: 'not applicable', age: '' };
  const source = profile.usageSource || {};
  const unit = source.unit === 'usd' ? 'USD' : '%';
  const value = source.remaining == null ? 'snapshot required' : `${source.remaining} ${unit}`;
  const observed = Date.parse(source.observedAt || '');
  if (!Number.isFinite(observed)) return { value, age: 'not recorded' };
  const minutes = Math.max(0, Math.floor((now - observed) / 60000));
  const hours = Math.floor(minutes / 60);
  const age = hours ? `${hours}h ${minutes % 60}m ago` : `${minutes} min ago`;
  return { value, age };
}
export function formatDuration(seconds) {
  const total = Math.max(0, Math.floor(Number(seconds) || 0));
  const hours = Math.floor(total / 3600); const minutes = Math.floor((total % 3600) / 60); const remainder = total % 60;
  return hours ? `${hours}h ${String(minutes).padStart(2, '0')}m ${String(remainder).padStart(2, '0')}s` : `${minutes}m ${String(remainder).padStart(2, '0')}s`;
}
export function formatRunStopReason(reason) {
  if (reason === 'provider-region-restricted') return 'Provider denied access from the current region (HTTP 403). Check where OpenAI is available before retrying.';
  if (reason === 'project-git-recovery-check-failed') return 'The interrupted-work checkpoint failed the Git check. Run git diff --cached --check in the project for details.';
  if (reason === 'iteration-limit-reached') return 'The configured Autopilot iteration limit was reached.';
  return reason;
}
export function elapsedSecondsSince(startedAt, now = Date.now()) {
  const started = typeof startedAt === 'number' ? startedAt : Date.parse(String(startedAt || ''));
  return Number.isFinite(started) ? Math.max(0, (now - started) / 1000) : 0;
}
function compact(value, maximum = 44) {
  const text = String(value || '').replace(/\s+/g, ' ').trim();
  return text.length > maximum ? `${text.slice(0, Math.max(0, maximum - 1)).trimEnd()}…` : text;
}
function commitText(commit) {
  if (!commit) return '—';
  const hash = typeof commit === 'object' ? commit.hash : String(commit).split(/\s+/, 1)[0];
  const subject = typeof commit === 'object' ? commit.subject : '';
  return `${String(hash || '').slice(0, 12)}${subject ? `  ${compact(subject)}` : ''}` || '—';
}
export function developmentHeaderRows({ project, profile, command, roadmap = {}, limitText = '', includeTerraLimits = true, run = null, now = Date.now() }) {
  const snapshot = profileSnapshotSummary(profile, now);
  const account = profile.credentialLabel || (profile.policy === 'local' ? 'Local inference' : 'not selected');
  const type = profile.policy === 'api' ? 'API' : profile.policy === 'oauth-managed' ? 'OAuth' : 'LOCAL';
  const reasoning = profile.reasoningVariant || 'provider default';
  const limits = limitText || (profile.policy === 'local' ? 'not applicable' : profile.policy === 'oauth-managed' ? 'provider-managed' : profile.limits?.mode || 'not configured');
  const estimate = profile.usageSource?.costTracking?.enabled ? 'local cost estimate enabled' : profile.policy === 'api' && profile.usageSource?.unit === 'usd' ? 'local cost estimate is off' : 'not applicable';
  const completed = Number(roadmap.completed || 0); const total = Number(roadmap.total || 0); const pending = Number(roadmap.pending || 0);
  const percent = total > 0 ? `${((completed / total) * 100).toFixed(1)}%` : '—';
  const roadmapText = roadmap.available
    ? `${chalk.green(`${completed}/${total} complete`)}  ${chalk.gray('│')}  ${chalk.yellow(`${pending} pending`)}  ${chalk.gray('│')}  ${chalk.cyan(percent)}`
    : chalk.yellow(roadmap.error || 'not available');
  const rows = [
    `  ${chalk.bold.cyan('Project')}   ${chalk.white(project.id)}  ${chalk.gray('│')}  ${chalk.bold.cyan('Command')}  ${chalk.yellow(command)}`,
    `  ${chalk.bold.cyan('Roadmap')}   ${roadmapText}`,
    `  ${chalk.bold.cyan('Profile')}   ${chalk.white(account)} ${chalk.gray(`(${type})`)}  ${chalk.gray('│')}  ${chalk.cyan(profile.model || 'not selected')}  ${chalk.gray('│')}  ${chalk.bold('Reasoning')} ${chalk.magenta(reasoning)}`
  ];
  if (includeTerraLimits) rows.push(`  ${chalk.bold.cyan('Snapshot')}  ${chalk.yellow(snapshot.value)}${snapshot.age ? chalk.gray(`  │  ${snapshot.age}`) : ''}  ${chalk.gray('│')}  ${chalk.bold.cyan('Limits')}  ${chalk.yellow(limits)}  ${chalk.gray('│')}  OpenCode ${chalk.white(estimate)}`);
  if (run) rows.push(`  ${chalk.bold.cyan('Run')}       ${chalk.white(formatDuration(run.elapsedSeconds))}  ${chalk.gray('│')}  ${chalk.bold.cyan('Last task')}  ${chalk.cyan(run.lastTask || '—')}  ${chalk.gray('│')}  ${chalk.bold.cyan('Last commit')}  ${chalk.gray(commitText(run.lastCommit))}`);
  return rows;
}

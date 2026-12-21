# Configuration reference

Terra Runner 2.4 stores normal configuration and runtime state in `%LOCALAPPDATA%\TerraRunner`. Use `-Portable` to keep state beside the installation.

## Dispatcher runtime and automatic OpenCode storage

Schema v12 includes `openCode.stores[]` with
`profiles[].authStoreId`. Runtime instance records and addressable controls
live next to the configuration under `runtime/`; they contain no
provider secrets or Terra budget/quota values.

Dispatcher instances are autonomous after launch: closing or restarting the
central dispatcher does not stop them. Choosing **Stop all and exit** remains
an explicit graceful-stop operation for the active instances.

Finished, failed, stopped, aborted, and orphaned instance manifests are disposable runtime records. Active records also retain a non-secret `iterationStartedAt` timestamp so the dispatcher can calculate live iteration duration after a refresh. Use **Development → Active instances** to browse records in pages of eight, remove one record, or clear all terminal records. The cleanup also removes only that record's `STOP`/`ABORT` directory. It never removes active instance records, project logs, reports, control-state, OpenCode stores, or the configuration.

There is no global selected project or profile. Legacy `activeProjectId`, active profile/account fields, global model/budget/reasoning values and `projects[].defaultProfileId` are removed on save; Development explicitly selects a project and profile for each launch.

Cloud profiles retain their source `authStoreId`. API profiles use the project's managed `opencode.db`. OAuth profiles use a separate database per project and credential under the same managed directory. The account picker reads the standalone source. An account visible only to the OpenCode background service must be reconnected in **System → OpenCode authentication storages** before Terra can use it.

For OAuth, Terra opens the OpenCode source database read-only and copies the selected OAuth credential directly into the private database in a SQLite transaction. On restart, Terra preserves a newer OpenCode refresh for the same saved login in that private database. The database engine transfers the stored value without returning it to Terra's JavaScript. No other credential is copied. OAuth verification requires Node.js 22.13 or later with `node:sqlite`.

Before each model iteration, Terra checks that OpenCode reports the expected database and only the selected OAuth credential, with its active flag set. The worker uses `--standalone` and that same `OPENCODE_DB`. The runner excludes inherited OpenAI and OpenCode API keys from OAuth launches. Verification failure blocks launch. Authentication rejection or billable usage reported during an OAuth iteration terminates the run.

Project-managed stores are diagnostic read-only entries in System. Local profiles use no managed store. Existing source stores remain available for login and profile selection.

Removing an inactive project configuration also permanently removes only that
project's managed DB and bootstrap lock. Project removal is refused while an
instance is active. Repositories, logs, reports, source profile stores, and
other projects' managed stores are not removed.

## Projects

Each project has a stable ID, absolute path, expected Git branch, roadmap filename, progress filename, and an `instructions` filename. `instructions` defaults to `PROJECT-INSTRUCTIONS.md`, is relative to the project root, and cannot escape it. The file must exist before Dry run, One iteration, or Autopilot can start. It may be new, staged, or modified only when it is the sole local Git change: the worker stages and commits exactly that existing file in its own documentation commit before task work. **Projects** has separate explicit actions for **Open project instructions**, **Open roadmap**, and **Open progress**. Its root menu also has **Open default project bootstrap prompt**, which opens the versioned global `PROJECT-BOOTSTRAP-PROMPT.md`; it does not create, configure, or modify a project. Opening an existing file is always user-initiated; Development only offers to create and open instructions when the file is missing. The worker rereads instructions before each new iteration, so a newly committed update applies to the next iteration.

`integrationHarness` is an optional relative `.ps1` path inside the same repository. It is intentionally empty for legacy projects. Dry run and Development fail closed if a configured harness is missing, but Terra never invokes it automatically. The worker receives only its path and the contract command `pwsh -NoProfile -ExecutionPolicy Bypass -File <harness> -Suite <id>`; credentials, `.env` contents, Compose options, and service output are not copied into Terra configuration, process arguments, events, or summaries. The agent may create, recreate and remove Docker/Compose resources declared by that selected project, but not another project's resources. When real persistence evidence requires it, the worker may repair a project-owned harness or use the project's local Compose tooling while keeping `.env` opaque; ordinary unit/static work remains possible without a harness.

`taskIdPattern` is optional. Without it, every Markdown checkbox is a roadmap task. When it is absent, Terra Runner still recognises conventional IDs such as `NTD-0109` in newly completed roadmap entries.

## Profiles

Profiles are stored under `openCode.profiles`. A profile holds non-secret account identity, model, reasoning variant, policy, optional provider snapshot, and limits. Terra Runner never stores an API key or OAuth token.

- `api`: a cloud API profile. It can use USD snapshots and hourly, daily, critical-minimum, or unlimited policies.
- `oauth-managed`: a cloud OAuth profile. It can use a manually observed quota snapshot and critical or freshness policies.
- `local`: local inference with no provider money or quota controls.

The Node UI imports accounts through `opencode auth list --format json` and models through `opencode models`. It uses OpenCode's normal account switch command at run time.

Use **Models and accounts → profile → Change model** to select another model for the same cloud provider, or another local model for a local profile. The profile keeps its account, limits, snapshot, and reasoning settings.

## Provider snapshots

A snapshot is a user-reported provider observation. It contains a unit (`usd` or `percent`), remaining amount, observation time, and a maximum acceptable age. It is not a provider API result.

For profiles using a snapshot guard, a main-window run, including dry run, fails closed when the snapshot is missing or stale. The UI asks for a fresh value immediately before that run rather than requiring manual JSON editing. Dispatcher instances do not read, write, or validate Terra budget or quota state.

To change the refresh interval, open **Configure provider snapshot** and leave the amount blank to keep the current observation. **Percentage snapshot history** shows up to 30 manual readings and their average decline in percentage points per hour. The calculation uses elapsed time and excludes intervals where the reported quota increased. Snapshot prompts show the resulting estimate after there are at least two comparable readings. Only manually reported values govern execution.

In interactive main-window Autopilot, an expired OAuth quota opens a prompt for the current provider-reported percentage. When the last percentage exceeds 50% and satisfies the profile limits, the current worker can finish before the prompt. After ten minutes without a response Terra can continue with the last eligible reading and checks again after the configured refresh interval. A lower reading still requires a reply, and the configured reserve applies throughout. Ctrl+C cancels the prompt and stops Autopilot. Unattended CLI runs exit with an actionable error when they need a new OAuth observation.

If the prompt stays unanswered for 10 minutes, Autopilot resumes from the last reported percentage only when it was above 50% and above the configured reserve. The deferral lasts one refresh interval in the current run. Terra preserves the last manual observation and prompts again the next time the interval expires. At 50% or below, Autopilot stays paused until the user responds or stops the run.

For a continuous run, the Node UI always applies the selected profile's snapshot policy. The direct PowerShell CLI additionally exposes the explicit `-SkipProviderSnapshotGuard` switch for an intentional temporary override. It bypasses provider snapshot freshness and threshold checks only; it does not bypass Git, timeout, no-progress, error, or manual-stop safeguards.

## Optional local OpenCode cost estimate

An API profile with a USD snapshot can enable `usageSource.costTracking` from the profile screen. The UI obtains an all-time local OpenCode cost baseline from `opencode stats --all --json`.

During later runs, Terra Runner calculates:

```text
estimated remaining = provider-reported snapshot - local OpenCode cost since baseline
```

This is a local estimate only. It may include usage from other projects recorded by the same OpenCode installation and must not be called provider balance. Saving a new provider snapshot disables this estimate until a new baseline is created.

## Autopilot execution

The Autopilot iteration count is selected per launch. `0` runs until Stop/Abort, and `1`–`1000` bounds the model iterations in that run. Before every iteration Terra rereads the roadmap and chooses the first eligible unchecked task in file order. Add `Depends on: PREFIX-0001, PREFIX-0002` or `Mode: interactive` on lines below a checkbox. Missing or open dependencies keep a task ineligible. Interactive work requires explicit window permission at launch, or `-AllowInteractiveTasks` in the CLI. A parent waits for its nested checkboxes and is then eligible for final verification. When no task is eligible, Autopilot reports the blockers and checks again while remaining available for packages. A single-iteration launch reports the blockers and returns.

A worker's `TERRA_TASK_DEFERRED` marker for the assigned task makes it ineligible for the rest of the run. The same applies once a task reaches `execution.maxConsecutiveUncompletedImplementationIterations` partial iterations without completion. The default is six per task, counted independently even when other tasks run in between.

### Roadmap inbox

Submit the following JSON shape using `pwsh -File .\terra-runner.ps1 -Project my-project -QueueRoadmapPackage .\idea.json`. A chat session with local access can write and submit that file. **Projects → Show roadmap inbox path** locates the local directory for the selected project. To drop files directly, write a temporary file and rename it to `.json` when complete.

```json
{
  "projectId": "my-project",
  "packageId": "idea-2026-001",
  "tasks": [
    { "id": "PREFIX-0042", "title": "Describe the change and its verification", "dependsOn": ["PREFIX-0041"], "mode": "auto" }
  ]
}
```

`dependsOn` and `mode` are optional. Dependencies must already exist in the roadmap or in the same package and must be acyclic. Terra processes packages under the project lock and commits each accepted package separately. The Git receipt makes a replay idempotent and rejects a different payload under the same package ID. Processed files receive an `.applied` or `.rejected` suffix. After fixing a rejected package, submit it again.

### Project-authorized planning

Set `roadmapValidator` in the project configuration to a tracked, project-relative PowerShell `.ps1` file to opt in. When an assigned task has multiple independently verifiable results, the worker can request a separate planning iteration before editing. The OpenCode planning agent proposes 2–4 subtasks. Terra checks the IDs and dependency graph, then runs the project validator as `pwsh -NoProfile -NonInteractive -File <validator> -RoadmapPath <candidate.md> -TaskId <parent-id>` from the project directory. A successful validator exits `0` and leaves the worktree clean. Terra commits the accepted roadmap separately, keeps the parent open, and selects eligible subtasks in roadmap order. The original task becomes available for final verification after all its subtasks close.

For an existing repository with an `origin` remote, Autopilot makes the configured `projects[].branch` usable automatically: it checks out an existing local or remote branch, or creates a new branch from the current clean checked-out branch and publishes it through the ordinary non-force push path. A dirty worktree, detached `HEAD`, missing `origin`, or missing Git repository is never auto-repaired; Autopilot remains in recovery waiting instead.

During a Node UI run, `S` or `Ctrl+C` creates a project `STOP` request and lets the current iteration finish. `X` creates an `ABORT` request and ends the active iteration at the next runner poll. A new UI launch clears stale control flags before execution.

## Recovery and retries

Settings are written atomically. If active JSON is invalid, the UI offers the newest valid backup and preserves the invalid file as a timestamped `.corrupt-*` copy.

`execution.transientRetryDelaySeconds` controls the pause between OpenCode network recovery checks. Temporary TLS/SSL and Git-remote outages wait indefinitely for connectivity while preserving the project lock; Stop or Abort ends that wait explicitly. `execution.maxTransientProviderRetries` (default `3`) and `execution.transientProviderRetryDelaySeconds` (default `30`) control bounded exponential retries for a narrowly recognised provider interruption, such as `provider.invalid-output` with “response ended unexpectedly”. In Autopilot, exhausted retry, Git, provider, worker and environment failures defer the assigned task and return to the scheduler instead of stopping the project. Legacy no-progress and WIP limits still protect One iteration; they no longer terminate Autopilot.

During an active OpenCode iteration, Terra stores a non-secret recovery marker
at `logs.root/<project-id>/recovery/inflight.json`. After an interrupted run,
the next model launch may recover only when the marker names the same project
and branch and its base commit is an ancestor of the current HEAD. It stages
the remaining worktree, validates it with `git diff --cached --check`, creates
a `chore(terra): recover interrupted run …` commit and pushes it with the
normal non-force retry policy. `last-recovery.json` records the resulting
commit. A clean successful iteration clears the marker. Dirty worktrees with
no valid marker are never auto-committed.

After a successful worker exit with no stream error, a clean-start worktree that
contains uncommitted partial implementation is handled sooner: Terra stages the
changes, validates `git diff --cached --check`, uses normal repository hooks by
creating `wip(terra): checkpoint <task-id> <run-id>`, and verifies its
non-force push. The checkpoint intentionally does not change the roadmap. A
hook/diff/event/abort/push failure stops the run with a specific reason for
review; recovery markers remain the power-loss fallback.

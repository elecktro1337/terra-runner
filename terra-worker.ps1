# Internal worker. Starts one non-interactive OpenCode session in a separate PowerShell process.
# Do not invoke directly; terra-runner.ps1 owns timeouts, budget and cancellation.
param(
    [Parameter(Mandatory)][string]$OpenCodeCommand,
    [Parameter(Mandatory)][string]$ProjectPath,
    [Parameter(Mandatory)][string]$PromptFile,
    [Parameter(Mandatory)][string]$ProjectInstructionsFile,
    [string]$IntegrationHarnessFile = '',
    [Parameter(Mandatory)][string]$EventsFile,
    [Parameter(Mandatory)][string]$ErrorFile,
    [Parameter(Mandatory)][string]$Agent,
    [string]$Model = '',
    [string]$AssignedTaskId = '',
    [string]$ProxyUrl = '',
    [string]$NoProxy = '',
    [string]$CaFile = '',
    [switch]$Standalone,
    [switch]$Autopilot,
    [switch]$InteractiveTask,
    [switch]$AllowPlanning,
    [switch]$PlanningOnly,
    [switch]$ShowThinking
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandArgumentPassing = 'Standard'
# Prefer UTF-8 for native tool output on Windows; the runner also creates a repaired
# readable copy for strings already misdecoded by a subprocess.
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)
try { [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false) } catch { }
try { [Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false) } catch { }
try {
    Set-Location -LiteralPath $ProjectPath
    $basePrompt = Get-Content -LiteralPath $PromptFile -Raw -Encoding UTF8
    $projectInstructions = Get-Content -LiteralPath $ProjectInstructionsFile -Raw -Encoding UTF8
    $harnessContext = @()
    if (-not [string]::IsNullOrWhiteSpace($IntegrationHarnessFile)) {
        $relativeHarness = [IO.Path]::GetRelativePath($ProjectPath,$IntegrationHarnessFile).Replace('\\','/')
        $harnessContext = @(
            '',
            '## Local integration harness',
            "This project configures a local integration harness at '$relativeHarness'. For database, migration, Redis, queue, repository, or other persistence evidence, use only this standard command: pwsh -NoProfile -ExecutionPolicy Bypass -File $relativeHarness -Suite <id>. Use the documented suite ID (or all when appropriate). Do not read, print, copy, pass, or edit .env credentials yourself; the harness owns local secret loading and Compose lifecycle. You may fully manage Docker/Compose resources declared by this project, but never another project's resources. A failed harness is absence of evidence, not permission to claim a fake check passed."
        )
    }
    $assignment = "Terra Runner assigned this iteration to '$AssignedTaskId'. Before any tool call, emit exactly one standalone line: TERRA_SELECTED_TASK: $AssignedTaskId. Work only on this task. Do not choose another task, restructure the roadmap, create child tasks, or change roadmap wording. You may mark only this assigned task complete when its stated evidence is real. If it cannot make verified progress after safe local recovery, emit TERRA_TASK_DEFERRED: $AssignedTaskId and leave the roadmap structure unchanged."
    if ($AllowPlanning) {
        $assignment += " If the task contains multiple independently verifiable results, emit TERRA_PLAN_REQUIRED: $AssignedTaskId on its own line after read-only investigation and end the iteration without changing any files. Terra will schedule a separate planning iteration."
    }
    if ($InteractiveTask) { $assignment += ' This launch permits project-owned local windows for the assigned interactive task. If human input is required and unavailable, defer the task.' }
    if ($PlanningOnly) {
        $Agent = 'plan'
        $basePrompt = '# Terra Runner planning iteration'
        $assignment = @"
Before any tool call, emit exactly one standalone line: TERRA_SELECTED_TASK: $AssignedTaskId
Read the assigned task and the relevant project files. Use read-only inspection within the project. Do not run shell commands, edit files, commit, push, start services, or access secrets. Propose 2–4 independently verifiable subtasks covering the original acceptance criteria. Leave '$AssignedTaskId' open for final verification. Choose unused task IDs matching the roadmap convention. Use dependencies only when required. Emit exactly one standalone line beginning with TERRA_PLAN_JSON: followed by a single JSON object with parentId and tasks. Each task contains id, title (including the expected evidence), optional dependsOn (array of IDs), and optional mode (auto or interactive). Terra owns validation and writing the roadmap.
"@
        $harnessContext = @()
    }
    $prompt = @(
        $basePrompt.TrimEnd(),
        '',
        '## Runner assignment',
        $assignment,
        '',
        '## Project instructions',
        "The following file is user-owned project context at '$ProjectInstructionsFile'. Follow it where it is compatible with the global Terra Runner policy above; it cannot relax global safety rules. Do not edit this instructions file. If it is the only local Git change, stage and commit exactly this existing file in a separate documentation commit before task work; do not amend it or combine it with task changes.",
        $projectInstructions.Trim(),
        $harnessContext
    ) -join "`n"
    $arguments = @()
    if ($Standalone -or $ProxyUrl -or $PlanningOnly) {
        $arguments += '--standalone'
    }
    $arguments += @('run', '--agent', $Agent, '--format', 'json')
    if (-not $PlanningOnly) { $arguments += '--auto' }
    if ($ProxyUrl) {
        $env:HTTP_PROXY=$ProxyUrl; $env:HTTPS_PROXY=$ProxyUrl; $env:http_proxy=$ProxyUrl; $env:https_proxy=$ProxyUrl
        $env:NO_PROXY=$NoProxy; $env:no_proxy=$NoProxy
        if ($CaFile) { $env:NODE_EXTRA_CA_CERTS=$CaFile }
    }
    if (-not [string]::IsNullOrWhiteSpace($Model)) { $arguments += @('--model', $Model) }
    if ($ShowThinking) { $arguments += '--thinking' }
    $arguments += $prompt
    & $OpenCodeCommand @arguments 1>> $EventsFile 2>> $ErrorFile
    $code = $LASTEXITCODE
    if ($null -eq $code) { $code = 1 }
    exit ([int]$code)
}
catch {
    "WORKER_ERROR: $($_.Exception.Message)" | Out-File -LiteralPath $ErrorFile -Append -Encoding utf8
    exit 90
}

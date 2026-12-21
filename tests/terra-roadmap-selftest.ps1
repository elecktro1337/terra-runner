# Offline integration test for task selection, the inbox, and planning.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$runner = Join-Path (Split-Path -Parent $PSScriptRoot) 'terra-runner.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) "terra-roadmap-test-$([guid]::NewGuid().ToString('N'))"
$repo = Join-Path $root 'repo'
$remote = Join-Path $root 'origin.git'
$configPath = Join-Path $root 'config.json'
$pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
$gitCommand = (Get-Command git -CommandType Application | Select-Object -First 1).Source
$child = $null
[void][IO.Directory]::CreateDirectory($repo)

function Git {
    & $gitCommand -C $repo @args
    if ($LASTEXITCODE) { throw "Git fixture failed: $args" }
}
function RunnerArgs([string[]]$Extra) {
    return @('-NoProfile','-File',$runner,'-Config',$configPath,'-Project','roadmap-test','-ProfileId','local','-UiEvents') + $Extra
}

try {
    Git init -q --bare $remote
    Git init -q -b work
    Git config user.name 'Terra Fixture'
    Git config user.email 'terra@example.invalid'
    [IO.File]::WriteAllText((Join-Path $repo 'NTD-ROADMAP.md'), @'
# Roadmap
- [ ] **NTD-0001** — Requires an interactive window
  Mode: interactive
- [ ] **NTD-0002** — Needs the window task first
  Depends on: NTD-0001
'@)
    [IO.File]::WriteAllText((Join-Path $repo 'PROJECT-INSTRUCTIONS.md'),'# Offline fixture')
    [IO.File]::WriteAllText((Join-Path $repo 'NTD-PROGRESS.md'),'# Progress')
    [IO.File]::WriteAllText((Join-Path $repo 'validate.ps1'), @'
param([string]$RoadmapPath, [string]$TaskId)
$text = Get-Content -LiteralPath $RoadmapPath -Raw
if ($TaskId -ne 'NTD-0003' -or $text -notmatch '(?m)^- \[ \] \*\*NTD-0003\*\*' -or $text -notmatch '(?m)^  - \[ \] \*\*NTD-0006\*\*' -or $text -notmatch 'Depends on: NTD-0005') { exit 1 }
[IO.File]::WriteAllText((Join-Path (Split-Path -Parent $PWD.Path) 'validated-plan'),$TaskId)
'@)
    Git add --all
    Git commit -qm 'Initial fixture'
    Git remote add origin $remote
    Git push -qu origin work
    $worker = Join-Path $root 'fake-opencode.ps1'
    [IO.File]::WriteAllText($worker, @'
[CmdletBinding(PositionalBinding=$false)]
param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest)
if ($Rest -contains '--help') { 'run --agent --format --auto'; exit 0 }
$prompt = $Rest[-1]
$id = [regex]::Match($prompt, 'TERRA_SELECTED_TASK: (NTD-\d{4})').Groups[1].Value
if (-not $id) { throw 'Worker received no assignment.' }
function Send([string]$Text) { @{type='text';part=@{text=$Text}} | ConvertTo-Json -Compress }
Send "TERRA_SELECTED_TASK: $id"
if ($id -in @('NTD-0008','NTD-0009')) {
    Add-Content -LiteralPath 'partial-work.mjs' -Value "// Verified partial work for $id"
    if ($id -eq 'NTD-0008') { Send "TERRA_TASK_DEFERRED: $id" }
    exit 0
}
if ($Rest -contains 'plan') {
    if ($Rest -contains '--auto') { throw 'Planning must not auto-approve permissions.' }
    Send 'TERRA_PLAN_JSON: {"parentId":"NTD-0003","tasks":[{"id":"NTD-0005","title":"Verify the first result"},{"id":"NTD-0006","title":"Verify the second result","dependsOn":["NTD-0005"]}]}'
    exit 0
}
$text = Get-Content -LiteralPath 'NTD-ROADMAP.md' -Raw
if ($id -eq 'NTD-0003' -and $text -notmatch 'NTD-0005') { Send "TERRA_PLAN_REQUIRED: $id"; exit 0 }
[IO.File]::WriteAllText((Join-Path $PWD 'NTD-ROADMAP.md'),($text -replace "(?m)^(\s*- )\[ \](?= \*\*$id\*\*)",'$1[x]'))
git add NTD-ROADMAP.md
git commit -qm "test: finish $id"
exit $LASTEXITCODE
'@)
    $cfg = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'fixtures/terra-config.json') | ConvertFrom-Json -AsHashtable
    $cfg.schemaVersion = 12
    $cfg.projects[0].id = 'roadmap-test'; $cfg.projects[0].path = $repo; $cfg.projects[0].branch = 'work'
    $cfg.projects[0].roadmapValidator = 'validate.ps1'
    $cfg.openCodeCommand = $worker
    $cfg.logs.root = Join-Path $root 'data'
    $cfg.openCode.profiles = @(@{ id='local'; model='local/mock'; provider='local'; policy='local' })
    [IO.File]::WriteAllText($configPath,($cfg | ConvertTo-Json -Depth 20))

    $package = Join-Path $root 'ideas.json'
    [IO.File]::WriteAllText($package, '{"projectId":"roadmap-test","packageId":"chat-ideas","tasks":[{"id":"NTD-0003","title":"Deliver two separately verifiable results"},{"id":"NTD-0004","title":"Follow-up","dependsOn":["NTD-0003"]}]}')
    $invalid = Join-Path $root 'invalid.json'
    [IO.File]::WriteAllText($invalid, '{"projectId":"roadmap-test","packageId":"invalid","tasks":[{"id":"NTD-0007","title":"Cycle","dependsOn":["NTD-0007"]}]}')
    $start = [Diagnostics.ProcessStartInfo]::new($pwsh)
    $start.UseShellExecute = $false; $start.RedirectStandardOutput = $true; $start.RedirectStandardError = $true
    foreach ($arg in (RunnerArgs @('-Continuous','-MaxIterations','5'))) { $start.ArgumentList.Add($arg) }
    $child = [Diagnostics.Process]::Start($start)
    $stderr = $child.StandardError.ReadToEndAsync()
    $events = [Collections.Generic.List[object]]::new()
    $queued = $false
    while ($true) {
        $read = $child.StandardOutput.ReadLineAsync()
        if (-not $read.Wait(40000)) { throw 'Timed out waiting for the roadmap fixture.' }
        $line = $read.GetAwaiter().GetResult()
        if ($null -eq $line) { break }
        if (-not $line.StartsWith('__TERRA_UI__')) { continue }
        $event = $line.Substring('__TERRA_UI__'.Length) | ConvertFrom-Json -AsHashtable
        $events.Add($event)
        if (-not $queued -and $event['type'] -eq 'iteration-started') { throw 'Model started with an entirely blocked roadmap.' }
        if (-not $queued -and $event['type'] -eq 'autopilot-queue') {
            if (($event['blocked'] -join ' ') -notmatch 'interactive window not allowed.*waiting for NTD-0001') { throw 'Expected both wait reasons.' }
            foreach ($file in $package,$package,$invalid) {
                & $pwsh @(RunnerArgs @('-QueueRoadmapPackage',$file))
                if ($LASTEXITCODE) { throw 'The live runner did not accept a package.' }
            }
            $queued = $true
        }
    }
    if (-not $child.WaitForExit(5000) -or $child.ExitCode) { throw "Autopilot failed: $($stderr.GetAwaiter().GetResult())" }
    $assignments = @($events | Where-Object { $_['type'] -eq 'iteration-started' } | ForEach-Object { $_['taskId'] })
    if (($assignments -join ',') -cne 'NTD-0003,NTD-0003,NTD-0005,NTD-0006,NTD-0003') { throw "Unexpected assignment sequence: $assignments" }
    if (@($events | Where-Object { $_['type'] -eq 'roadmap-package-applied' }).Count -ne 1 -or
        @($events | Where-Object { $_['type'] -eq 'roadmap-package-rejected' }).Count -ne 1 -or
        @($events | Where-Object { $_['type'] -eq 'roadmap-plan-saved' }).Count -ne 1) { throw 'Expected one package, one rejected cycle, and one validated plan.' }
    if ([IO.File]::ReadAllText((Join-Path $root 'validated-plan')) -ne 'NTD-0003') { throw 'The project validator did not check the proposed plan.' }
    $subjects = @(Git log --format=%s)
    if (@($subjects | Where-Object { $_ -eq 'docs(terra): queue chat-ideas' }).Count -ne 1 -or 'docs(terra): plan NTD-0003' -notin $subjects) { throw 'Expected separate idempotent roadmap commits.' }
    $once = & $pwsh @(RunnerArgs @('-Once','-AllowInteractiveTasks'))
    if ($LASTEXITCODE -or ($once -join "`n") -notmatch '"taskId":"NTD-0001"') { throw 'Explicit window permission did not enable the first task.' }
    if ((Git rev-parse HEAD) -ne (Git --git-dir $remote rev-parse refs/heads/work)) { throw 'Git origin did not receive the fixture commits.' }
    Write-Host 'PASS: blocked selection, live idempotent inbox, validated planning, and explicit interactive permission.'

    [IO.File]::WriteAllText((Join-Path $repo 'NTD-ROADMAP.md'), @'
- [ ] **NTD-0008** — Worker reports an unresolved prerequisite
- [ ] **NTD-0009** — Makes partial progress without completion
- [ ] **NTD-0010** — Independent completion
'@)
    Git add -- NTD-ROADMAP.md
    Git commit -qm 'test: add deferral and partial-progress fixtures'
    Git push -q origin work
    $cfg.execution.maxConsecutiveUncompletedImplementationIterations = 2
    [IO.File]::WriteAllText($configPath,($cfg | ConvertTo-Json -Depth 20))
    $runOutput = & $pwsh @(RunnerArgs @('-Continuous','-MaxIterations','4'))
    if ($LASTEXITCODE) { throw 'Autopilot failed during the deferral fixture.' }
    $events = @($runOutput | Where-Object { $_.StartsWith('__TERRA_UI__') } | ForEach-Object {
        $_.Substring('__TERRA_UI__'.Length) | ConvertFrom-Json -AsHashtable
    })
    $assignments = @($events | Where-Object { $_['type'] -eq 'iteration-started' } | ForEach-Object { $_['taskId'] })
    if (($assignments -join ',') -cne 'NTD-0008,NTD-0009,NTD-0009,NTD-0010') { throw "Unexpected assignment sequence: $assignments" }
    $checkpoint = Get-Content -LiteralPath (Join-Path $repo 'partial-work.mjs')
    if ($checkpoint.Count -ne 3 -or ((Git log -1 --format=%s) -ne 'test: finish NTD-0010')) {
        throw 'Expected three saved checkpoints followed by the independent task.'
    }
    Write-Host 'PASS: worker deferrals and the per-task partial progress limit free the queue for the next task.'
} finally {
    if ($null -ne $child) {
        if (-not $child.HasExited) { $child.Kill($true); [void]$child.WaitForExit(5000) }
        $child.Dispose()
    }
    $resolved = (Resolve-Path -LiteralPath $root).ProviderPath
    if ($resolved -eq $root -and (Split-Path -Leaf $resolved) -match '^terra-roadmap-test-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}

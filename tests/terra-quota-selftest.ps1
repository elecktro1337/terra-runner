# Offline quota-refresh regression. The mock worker and Git origin are local.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$runnerRoot = Split-Path -Parent $PSScriptRoot
$root = Join-Path ([IO.Path]::GetTempPath()) "terra-quota-test-$([guid]::NewGuid().ToString('N'))"
$repo = Join-Path $root 'repo'
$remote = Join-Path $root 'remote.git'
$configPath = Join-Path $root 'terra-config.json'
$mock = Join-Path $root 'worker.ps1'
$branch = 'codex/terra'
[void][IO.Directory]::CreateDirectory($repo)
$child = $null

function Run-Git([string[]]$Arguments) {
    $out = & git @Arguments
    if ($LASTEXITCODE -ne 0) { throw "Git fixture command failed: $($Arguments -join ' ')" }
    return $out
}

function Save-FixtureConfig {
    $temporary = "$configPath.next"
    [IO.File]::WriteAllText($temporary,($config | ConvertTo-Json -Depth 20))
    [IO.File]::Move($temporary,$configPath,$true)
}

function Start-FixtureRunner([bool]$Interactive) {
    $info = [Diagnostics.ProcessStartInfo]::new((Join-Path $PSHOME 'pwsh.exe'))
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $arguments = @('-NoProfile','-File',(Join-Path $runnerRoot 'terra-runner.ps1'),'-Project','quota-test','-ProfileId','mock-profile',
        '-Config',$configPath,'-Continuous','-MaxIterations','1','-UiEvents')
    if ($Interactive) { $arguments += '-PromptForQuotaRefresh' }
    foreach ($argument in $arguments) { $info.ArgumentList.Add($argument) }
    $info.Environment['TERRA_QUOTA_FIXTURE_WORKER'] = Join-Path $PSScriptRoot 'mock-opencode.ps1'
    $info.Environment['TERRA_QUOTA_FIXTURE_MARKER'] = Join-Path $root 'wait-once'
    return [Diagnostics.Process]::Start($info)
}

try {
    Run-Git @('init','-q','--bare',$remote)
    Run-Git @('init','-q','-b',$branch,$repo)
    Run-Git @('-C',$repo,'config','user.email','terra-quota@example.invalid')
    Run-Git @('-C',$repo,'config','user.name','Terra Quota Fixture')
    [IO.File]::WriteAllText((Join-Path $repo 'NTD-ROADMAP.md'),'- [ ] **NTD-0001 [P0]** — Complete after quota renewal')
    [IO.File]::WriteAllText((Join-Path $repo 'NTD-PROGRESS.md'),'# Progress')
    [IO.File]::WriteAllText((Join-Path $repo 'PROJECT-INSTRUCTIONS.md'),'# Offline fixture rules')
    Run-Git @('-C',$repo,'add','.')
    Run-Git @('-C',$repo,'commit','-qm','Initial fixture')
    Run-Git @('-C',$repo,'remote','add','origin',$remote)
    Run-Git @('-C',$repo,'push','-q','-u','origin',$branch)

    $worker = @'
[CmdletBinding(PositionalBinding=$false)]
param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest)
$ErrorActionPreference = 'Stop'
$marker = $env:TERRA_QUOTA_FIXTURE_MARKER
if ($Rest[0] -eq 'run' -and $Rest -notcontains '--help' -and -not [IO.File]::Exists($marker)) {
    [IO.File]::WriteAllText($marker,'waiting for quota deadline')
    '{"type":"text","part":{"text":"TERRA_SELECTED_TASK: NTD-0001"}}'
    Start-Sleep -Seconds 25
    exit 4
}
& $env:TERRA_QUOTA_FIXTURE_WORKER @Rest
exit $LASTEXITCODE
'@
    [IO.File]::WriteAllText($mock,$worker)
    $config = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'fixtures/terra-config.json') | ConvertFrom-Json -AsHashtable
    $config.schemaVersion = 12
    $config.projects[0].id = 'quota-test'
    $config.projects[0].path = $repo
    $config.projects[0].taskIdPattern = 'NTD-\d{4}'
    $config.openCodeCommand = $mock
    $config.logs.root = Join-Path $root 'data'
    $quota = [ordered]@{
        kind='snapshot'; unit='percent'; remaining=74; reserve=5; maxAgeMinutes=0.2
        observedAt=[DateTimeOffset]::UtcNow.AddHours(-1).ToString('o')
    }
    $config.openCode.profiles = @([ordered]@{
        id='mock-profile'; provider='openai'; credentialId='mock-oauth'; credentialLabel='Mock OAuth'
        policy='oauth-managed'; model='openai/mock'; limitPolicy=[ordered]@{mode='critical'}; usageSource=$quota
    })
    Save-FixtureConfig

    $child = Start-FixtureRunner $false
    $out = $child.StandardOutput.ReadToEndAsync()
    $err = $child.StandardError.ReadToEndAsync()
    if (!$child.WaitForExit(20000) -or $child.ExitCode -eq 0 -or $err.GetAwaiter().GetResult() -notmatch 'Provider snapshot is stale') {
        throw 'Without an interactive host, a stale snapshot should fail promptly with an actionable error.'
    }
    $child.Dispose()
    $child = Start-FixtureRunner $true
    $err = $child.StandardError.ReadToEndAsync()
    $events = [Collections.Generic.List[object]]::new()
    $requests = 0
    $deadline = [DateTime]::UtcNow.AddSeconds(65)
    while ([DateTime]::UtcNow -lt $deadline) {
        $read = $child.StandardOutput.ReadLineAsync()
        if (!$read.Wait(30000)) { throw 'Timed out waiting for the next runner event.' }
        $line = $read.GetAwaiter().GetResult()
        if ($null -eq $line) { break }
        if (!$line.StartsWith('__TERRA_UI__')) { continue }
        $event = $line.Substring('__TERRA_UI__'.Length) | ConvertFrom-Json
        $events.Add($event)
        if ($event.type -eq 'provider-quota-refresh-required') {
            $requests++
            if ($requests -eq 1 -and [IO.File]::Exists($child.StartInfo.Environment['TERRA_QUOTA_FIXTURE_MARKER'])) { throw 'The worker started using an expired quota.' }
            if ($requests -gt 2) { throw 'Unexpected repeat quota prompt.' }
            $quota.remaining = 72
            $quota.observedAt = [DateTimeOffset]::UtcNow.ToString('o')
            Save-FixtureConfig
        }
    }
    if (!$child.WaitForExit(5000) -or $child.ExitCode -ne 0) {
        $stderr = if ($child.HasExited) { $err.GetAwaiter().GetResult() } else { 'runner did not exit' }
        throw "The interactive fixture did not finish: $stderr"
    }
    $types = $events | ForEach-Object type
    $expectedTypes = @('provider-quota-refresh-required','provider-quota-refreshed','iteration-started',
        'iteration-finished','provider-quota-refresh-required','provider-quota-refreshed','iteration-started','iteration-finished')
    $actualTypes = @($types | Where-Object { $_ -in $expectedTypes })
    if (($actualTypes -join ',') -cne ($expectedTypes -join ',')) { throw "Unexpected event sequence: $($actualTypes -join ', ')" }
    $runs = @($events | Where-Object type -eq 'iteration-finished')
    if ($requests -ne 2 -or $runs[0].stoppedReason -ne 'provider-quota-refresh-required' -or
        $runs[1].completedTaskIds -notcontains 'NTD-0001' -or $runs[1].iteration -ne 1) {
        throw 'An expired quota must retry the interrupted iteration without consuming the one-iteration limit.'
    }
    if ((Run-Git @('-C',$repo,'rev-parse','HEAD')) -ne (Run-Git @('-C',$remote,'rev-parse',"refs/heads/$branch"))) {
        throw 'The completion was not published to the local origin.'
    }
    Write-Host 'PASS: stale OAuth quota pauses, requests an update and resumes the same bounded Autopilot process.'
} finally {
    if ($null -ne $child) {
        if (!$child.HasExited) { $child.Kill($true); [void]$child.WaitForExit(5000) }
        $child.Dispose()
    }
    $resolved = (Resolve-Path -LiteralPath $root).ProviderPath
    if ($resolved -eq $root -and (Split-Path -Leaf $resolved) -match '^terra-quota-test-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}

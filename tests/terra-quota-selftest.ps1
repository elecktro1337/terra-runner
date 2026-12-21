# Offline quota-refresh regression. The mock worker and Git origin are local.
param([ValidateSet('Reply','Timeout','Threshold','RecoveryCheck','OAuthRejected','OAuthBilled','OAuthRegionRestricted')][string]$Scenario = 'Reply')
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$runnerRoot = Split-Path -Parent $PSScriptRoot
$runnerPath = Join-Path $runnerRoot 'terra-runner.ps1'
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

function Start-FixtureRunner([bool]$Interactive, [string]$Instance = '') {
    $info = [Diagnostics.ProcessStartInfo]::new((Join-Path $PSHOME 'pwsh.exe'))
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $maxIterations = if ($Scenario -in @('OAuthRegionRestricted','Timeout')) { '2' } else { '1' }
    $arguments = @('-NoProfile','-File',$runnerPath,'-Project','quota-test','-Config',$configPath,'-Continuous','-MaxIterations',$maxIterations,'-UiEvents')
    if ($Instance) { $arguments += @('-InstanceId',$Instance) } else { $arguments += @('-ProfileId','mock-profile') }
    if ($Interactive) { $arguments += '-PromptForQuotaRefresh' }
    foreach ($argument in $arguments) { $info.ArgumentList.Add($argument) }
    $info.Environment['TERRA_QUOTA_FIXTURE_WORKER'] = Join-Path $PSScriptRoot 'mock-opencode.ps1'
    $info.Environment['TERRA_QUOTA_FIXTURE_MARKER'] = Join-Path $root 'wait-once'
    $info.Environment['TERRA_MOCK_SOURCE_DB'] = Join-Path $root 'source.db'
    if ($Scenario -eq 'RecoveryCheck') { $info.Environment['TERRA_QUOTA_FIXTURE_DIRTY'] = '1' }
    if ($Scenario -eq 'Timeout') { $info.Environment['TERRA_QUOTA_FIXTURE_FINISH_FIRST'] = '1' }
    if ($Scenario -eq 'OAuthRejected') { $info.Environment['TERRA_MOCK_OAUTH_SWITCH_NOOP'] = '1' }
    if ($Scenario -eq 'OAuthBilled') { $info.Environment['TERRA_MOCK_OAUTH_BILLED'] = '1' }
    if ($Scenario -eq 'OAuthRegionRestricted') { $info.Environment['TERRA_QUOTA_FIXTURE_REGION_RESTRICTED'] = '1' }
    return [Diagnostics.Process]::Start($info)
}

try {
    Run-Git @('init','-q','--bare',$remote)
    Run-Git @('init','-q','-b',$branch,$repo)
    Run-Git @('-C',$repo,'config','user.email','terra-quota@example.invalid')
    Run-Git @('-C',$repo,'config','user.name','Terra Quota Fixture')
    [IO.File]::WriteAllText((Join-Path $repo 'NTD-ROADMAP.md'),'- [ ] **NTD-0001 [P0]** — Complete after quota renewal')
    if ($Scenario -eq 'Timeout') {
        [IO.File]::AppendAllText((Join-Path $repo 'NTD-ROADMAP.md'), [Environment]::NewLine + '- [ ] **NTD-0002 [P0]** — Complete after an unanswered quota prompt')
    }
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
if ($Rest -contains 'run' -and $Rest -notcontains '--help' -and $env:TERRA_QUOTA_FIXTURE_REGION_RESTRICTED -eq '1') {
    '{"type":"text","part":{"text":"TERRA_SELECTED_TASK: NTD-0001"}}'
    '{"type":"error","error":{"type":"provider.auth","status":403,"message":"Forbidden","response":{"body":"{\"error\":{\"code\":\"unsupported_country_region_territory\"}}"}}}'
    exit 1
}
if ($Rest -contains 'run' -and $Rest -notcontains '--help' -and -not [IO.File]::Exists($marker)) {
    [IO.File]::WriteAllText($marker,'waiting for quota deadline')
    if ($env:TERRA_QUOTA_FIXTURE_DIRTY -eq '1') {
        [IO.File]::WriteAllText((Join-Path $PWD 'interrupted.txt'), 'unfinished work ' + [Environment]::NewLine)
    }
    '{"type":"text","part":{"text":"TERRA_SELECTED_TASK: NTD-0001"}}'
    if ($env:TERRA_QUOTA_FIXTURE_FINISH_FIRST -eq '1') {
        Start-Sleep -Seconds 15
        $roadmap = Join-Path $PWD 'NTD-ROADMAP.md'
        [IO.File]::WriteAllText($roadmap, ([IO.File]::ReadAllText($roadmap).Replace('- [ ] **NTD-0001', '- [x] **NTD-0001')))
        git add -- NTD-ROADMAP.md
        if ($LASTEXITCODE) { exit $LASTEXITCODE }
        git commit -qm 'test: complete the iteration across the quota deadline'
        exit $LASTEXITCODE
    }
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
    if ($Scenario -in @('OAuthBilled','OAuthRegionRestricted')) {
        $quota.maxAgeMinutes = 120
        [IO.File]::WriteAllText((Join-Path $root 'wait-once'),'skip the quota interruption fixture')
    }
    Save-FixtureConfig

    $child = Start-FixtureRunner $false
    $out = $child.StandardOutput.ReadToEndAsync()
    $err = $child.StandardError.ReadToEndAsync()
    if ($Scenario -eq 'OAuthRejected') {
        if (!$child.WaitForExit(20000) -or $child.ExitCode -eq 0 -or
            $err.GetAwaiter().GetResult() -notmatch 'OAuth verification failed' -or
            $out.GetAwaiter().GetResult() -match 'iteration-started' -or
            (Test-Path -LiteralPath (Join-Path $root 'wait-once'))) { throw 'A rejected OAuth selection must terminate before launching a model.' }
        $child.Dispose()
        $child = $null
        $instance = [guid]::NewGuid().ToString()
        $instances = Join-Path $root 'runtime/instances'
        [void][IO.Directory]::CreateDirectory($instances)
        $manifest = @{ projectId='quota-test'; profile=$config.openCode.profiles[0] }
        [IO.File]::WriteAllText((Join-Path $instances "$instance.json"),($manifest | ConvertTo-Json -Depth 20))
        $child = Start-FixtureRunner $false $instance
        $out = $child.StandardOutput.ReadToEndAsync()
        $err = $child.StandardError.ReadToEndAsync()
        if (!$child.WaitForExit(20000) -or $child.ExitCode -eq 0 -or
            $err.GetAwaiter().GetResult() -notmatch 'OAuth verification failed' -or
            $out.GetAwaiter().GetResult() -match 'iteration-started' -or
            (Test-Path -LiteralPath (Join-Path $root 'wait-once'))) { throw 'A dispatcher instance must enforce OAuth verification with budget limits disabled.' }
        Write-Host 'PASS: unconfirmed OAuth stops the main window and dispatcher before model launch.'
        return
    }
    if ($Scenario -eq 'OAuthBilled') {
        if (!$child.WaitForExit(20000) -or $child.ExitCode -eq 0 -or
            $err.GetAwaiter().GetResult() -notmatch 'billable usage during an OAuth run' -or
            ([regex]::Matches($out.GetAwaiter().GetResult(),'"type":"iteration-started"')).Count -ne 1) {
            throw 'Unexpected simulated cost must terminate the OAuth run.'
        }
        Write-Host 'PASS: simulated billable usage terminates the OAuth run.'
        return
    }
    if ($Scenario -eq 'OAuthRegionRestricted') {
        if (!$child.WaitForExit(20000) -or $child.ExitCode -eq 0) { throw 'A regional restriction must stop Autopilot.' }
        $transcript = $out.GetAwaiter().GetResult()
        $events = @($transcript -split '\r?\n' | Where-Object { $_.StartsWith('__TERRA_UI__') } | ForEach-Object { $_.Substring('__TERRA_UI__'.Length) | ConvertFrom-Json -AsHashtable })
        $failure = @($events | Where-Object { $_.type -eq 'runner-failed' })
        $finished = @($events | Where-Object { $_.type -eq 'iteration-finished' })
        if ($failure.Count -ne 1 -or $failure[0].reason -ne 'provider-region-restricted' -or
            $finished.Count -ne 1 -or $finished[0].stoppedReason -ne 'provider-region-restricted' -or
            @($events | Where-Object { $_.type -eq 'iteration-started' }).Count -ne 1 -or
            $err.GetAwaiter().GetResult() -notmatch 'current region \(HTTP 403\)') {
            throw 'The regional restriction must be reported without an OAuth login error or a second model start.'
        }
        Write-Host 'PASS: a simulated provider 403 regional restriction stops OAuth Autopilot with the regional diagnosis.'
        return
    }
    if (!$child.WaitForExit(20000) -or $child.ExitCode -eq 0 -or $err.GetAwaiter().GetResult() -notmatch 'Provider snapshot is stale') {
        throw 'Without an interactive host, a stale snapshot should fail promptly with an actionable error.'
    }
    $child.Dispose()
    if ($Scenario -ne 'Reply') {
        # Exercise the real polling loop with a short deadline in a disposable copy.
        $runnerText = [IO.File]::ReadAllText($runnerPath)
        $deadlineSetting = '$responseTimeout = [timespan]::FromMinutes(10)'
        if (-not $runnerText.Contains($deadlineSetting)) { throw 'Expected the default ten-minute quota prompt deadline.' }
        $runnerPath = Join-Path $root 'terra-runner.ps1'
        [IO.File]::WriteAllText($runnerPath, $runnerText.Replace($deadlineSetting, '$responseTimeout = [timespan]::FromSeconds(2)'))
        foreach ($file in 'terra-core.psm1','terra-roadmap.psm1','terra-prompt.md','terra-worker.ps1') {
            Copy-Item -LiteralPath (Join-Path $runnerRoot $file) -Destination $root
        }
        $runnerLibrary = Join-Path $root 'node-ui/lib'
        [void][IO.Directory]::CreateDirectory($runnerLibrary)
        foreach ($file in 'oauth-runtime.mjs','project-auth-stores.mjs') {
            Copy-Item -LiteralPath (Join-Path $runnerRoot "node-ui/lib/$file") -Destination $runnerLibrary
        }
    }
    $child = Start-FixtureRunner $true
    $err = $child.StandardError.ReadToEndAsync()
    $events = [Collections.Generic.List[object]]::new()
    $transcript = [Collections.Generic.List[string]]::new()
    $requests = 0
    $deadline = [DateTime]::UtcNow.AddSeconds(65)
    while ([DateTime]::UtcNow -lt $deadline) {
        $read = $child.StandardOutput.ReadLineAsync()
        if (!$read.Wait(30000)) {
            $child.Kill($true)
            throw "Timed out waiting for the next runner event.`n$($transcript | Select-Object -Last 12 | Out-String)`n$($err.GetAwaiter().GetResult())"
        }
        $line = $read.GetAwaiter().GetResult()
        if ($null -eq $line) { break }
        $transcript.Add($line)
        if (!$line.StartsWith('__TERRA_UI__')) { continue }
        $event = $line.Substring('__TERRA_UI__'.Length) | ConvertFrom-Json
        $events.Add($event)
        if ($event.type -eq 'provider-quota-refresh-required') {
            $requests++
            if ($requests -eq 1 -and [IO.File]::Exists($child.StartInfo.Environment['TERRA_QUOTA_FIXTURE_MARKER'])) { throw 'The worker started using an expired quota.' }
            if ($requests -gt 2) { throw 'Unexpected repeat quota prompt.' }
            if ($Scenario -eq 'Timeout' -and $requests -eq 2) { continue }
            if ($Scenario -eq 'Threshold' -and $requests -eq 2) { Start-Sleep -Seconds 3 }
            $quota.remaining = if ($Scenario -ne 'Timeout' -and $requests -eq 1) { 50 } else { 72 }
            $quota.observedAt = [DateTimeOffset]::UtcNow.ToString('o')
            Save-FixtureConfig
        }
    }
    if ($Scenario -eq 'RecoveryCheck') {
        $expected = 'provider-quota-refresh-required,provider-quota-refreshed,iteration-started,iteration-finished,provider-quota-refresh-required,provider-quota-refreshed,runner-failed'
        $actual = @($events | Where-Object type -in ($expected -split ',') | ForEach-Object type) -join ','
        if (!$child.WaitForExit(5000) -or $child.ExitCode -eq 0 -or $actual -cne $expected -or
            $events[$events.Count - 1].reason -ne 'project-git-recovery-check-failed' -or
            (Run-Git @('-C',$repo,'diff','--cached','--name-only')) -cne 'interrupted.txt') {
            throw "Expected a quota prompt before the Git recovery check stopped the run. Events: $actual"
        }
        Write-Host 'PASS: Autopilot requests a fresh quota before Git recovery and reports its blocker while preserving the staged work.'
        return
    }
    if (!$child.WaitForExit(5000) -or $child.ExitCode -ne 0) {
        $stderr = if ($child.HasExited) { $err.GetAwaiter().GetResult() } else { 'runner did not exit' }
        throw "The interactive fixture did not finish: $stderr"
    }
    $types = $events | ForEach-Object type
    $resolution = if ($Scenario -eq 'Timeout') { 'provider-quota-refresh-deferred' } else { 'provider-quota-refreshed' }
    $expectedTypes = @('provider-quota-refresh-required','provider-quota-refreshed','iteration-started',
        'iteration-finished','provider-quota-refresh-required',$resolution,'iteration-started','iteration-finished')
    $actualTypes = @($types | Where-Object { $_ -in ($expectedTypes + 'provider-quota-refresh-deferred') })
    if (($actualTypes -join ',') -cne ($expectedTypes -join ',')) { throw "Unexpected event sequence: $($actualTypes -join ', ')" }
    $runs = @($events | Where-Object type -eq 'iteration-finished')
    if ($Scenario -eq 'Timeout') {
        if ($requests -ne 2 -or $runs[0].stoppedReason -or $runs[0].completedTaskIds -notcontains 'NTD-0001' -or
            $runs[1].completedTaskIds -notcontains 'NTD-0002' -or $runs[1].iteration -ne 2) {
            throw 'An eligible active worker must finish before the quota prompt, then the timeout must allow the next iteration.'
        }
    } elseif ($requests -ne 2 -or $runs[0].stoppedReason -ne 'provider-quota-refresh-required' -or
        $runs[1].completedTaskIds -notcontains 'NTD-0001' -or $runs[1].iteration -ne 1) {
        throw 'An expired quota must retry the interrupted iteration without consuming the one-iteration limit.'
    }
    if ((Run-Git @('-C',$repo,'rev-parse','HEAD')) -ne (Run-Git @('-C',$remote,'rev-parse',"refs/heads/$branch"))) {
        throw 'The completion was not published to the local origin.'
    }
    if ($Scenario -eq 'Timeout') {
        $persisted = (Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json -AsHashtable).openCode.profiles[0].usageSource
        if ([DateTimeOffset]$persisted.observedAt -ne [DateTimeOffset]$quota.observedAt -or $persisted.remaining -ne $quota.remaining) { throw 'A timeout must preserve the last manual observation.' }
    }
    Write-Host "PASS ($Scenario): stale OAuth quota pauses and resumes the same bounded Autopilot process."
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

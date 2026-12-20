# Offline fake OpenCode for terra-selftest.ps1. NEVER use with real projects.
[CmdletBinding(PositionalBinding=$false)]
param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest)
$ErrorActionPreference = 'Stop'
if ($Rest.Count -eq 0) { exit 2 }
$standalone = $Rest[0] -eq '--standalone'
if ($standalone) { $Rest = @($Rest | Select-Object -Skip 1) }
$cmd = $Rest[0]
if ($env:TERRA_MOCK_CALL_LOG) {
    [System.IO.File]::AppendAllText($env:TERRA_MOCK_CALL_LOG,($Rest -join ' ') + "`n",[System.Text.UTF8Encoding]::new($false))
}
if ($env:TERRA_MOCK_SOURCE_DB -and $cmd -in @('auth','debug')) {
    $authMock = Join-Path $PSScriptRoot 'mock-oauth-accounts.mjs'
    if ($cmd -eq 'debug') { & node --no-warnings $authMock @Rest; exit $LASTEXITCODE }
    if (-not $standalone) { exit 2 }
    if ($Rest[0] -eq 'auth' -and $Rest[1] -eq 'import') {
        [Console]::In.ReadToEnd() | & node --no-warnings $authMock '--standalone' @Rest
    } else { & node --no-warnings $authMock '--standalone' @Rest }
    exit $LASTEXITCODE
}
if ($cmd -eq 'auth') {
    if ($Rest.Count -ge 3 -and $Rest[1] -eq 'list' -and $Rest -contains '--format') {
        '[{"id":"openai","name":"OpenAI","connections":[{"type":"credential","id":"mock-oauth","label":"Mock OAuth","method":"oauth"},{"type":"credential","id":"mock-key","label":"Mock API","method":"key"}]}]'
        exit 0
    }
    if ($Rest.Count -ge 2 -and $Rest[1] -eq 'switch') { exit 0 }
    exit 2
}
if ($cmd -eq 'stats') {
    if ($Rest -contains '--help') { 'Stats options: --days --json'; exit 0 }
    if ($env:TERRA_MOCK_BROKEN_STATS -eq '1') { 'unavailable'; exit 0 }
    $cost = if (($Rest -contains '--all') -and $env:TERRA_MOCK_ALL_COST) { $env:TERRA_MOCK_ALL_COST }
            elseif ($env:TERRA_MOCK_COST) { $env:TERRA_MOCK_COST } else { '0.15' }
    # Mirror the OpenCode v2.2.x stats --days 0 --json response shape.
    ('{"range":{"from":1793653200000,"to":1793725397066},"sessions":1,"tokens":{"input":900,"output":300,"reasoning":0,"cache":{"read":0,"write":0}},"cost":' + $cost + '}')
    exit 0
}
if ($cmd -eq 'run') {
    if ($Rest -contains '--help') { 'Run options: --agent --format --auto --model'; exit 0 }
    if ($env:TERRA_MOCK_PROVIDER_INVALID_OUTPUT_ONCE -eq '1') {
        if ([string]::IsNullOrWhiteSpace($env:TERRA_MOCK_STATE_DIR)) { throw 'TERRA_MOCK_STATE_DIR is required for provider interruption simulation.' }
        [void][IO.Directory]::CreateDirectory($env:TERRA_MOCK_STATE_DIR)
        $marker = Join-Path $env:TERRA_MOCK_STATE_DIR 'provider-invalid-output-once.marker'
        if (-not (Test-Path -LiteralPath $marker)) {
            [IO.File]::WriteAllText($marker,'failed once')
            '{"type":"error","error":{"type":"provider.invalid-output","message":"The provider response ended unexpectedly.","status":200}}'
            exit 1
        }
    }
    if ($env:TERRA_MOCK_TLS_ONCE -eq '1') {
        if ([string]::IsNullOrWhiteSpace($env:TERRA_MOCK_STATE_DIR)) { throw 'TERRA_MOCK_STATE_DIR is required for TLS simulation.' }
        [void][IO.Directory]::CreateDirectory($env:TERRA_MOCK_STATE_DIR)
        $marker = Join-Path $env:TERRA_MOCK_STATE_DIR 'tls-once.marker'
        if (-not (Test-Path -LiteralPath $marker)) {
            [IO.File]::WriteAllText($marker,'failed once')
            '{"type":"error","error":{"message":"TLS handshake connection reset"}}'
            exit 1
        }
    }
    if ($env:TERRA_MOCK_BLOCKED -eq '1') {
        '{"type":"text","part":{"text":"NO_ACTIONABLE_TASKS`n`nNTD-0101 is blocked: local Docker daemon is unavailable. Roadmap dependencies prohibit the next stage."}}'
        exit 0
    }
    if ($env:TERRA_MOCK_NO_ACTIONABLE -eq '1') {
        '{"type":"text","part":{"text":"NO_ACTIONABLE_TASKS"}}'
        exit 0
    }
    $repo = (Get-Location).Path
    $assignedTask = 'NTD-0001'
    $prompt = [string]$Rest[-1]
    $assignment = [regex]::Match($prompt,"Terra Runner assigned this iteration to '([A-Z][A-Z0-9_-]*-\d+)'",[Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($assignment.Success) { $assignedTask = $assignment.Groups[1].Value.ToUpperInvariant() }
    ('{"type":"text","part":{"text":"TERRA_SELECTED_TASK: ' + $assignedTask + '"}}')
    if ($env:TERRA_MOCK_CLEAN_STOP -eq '1') {
        '{"type":"step_finish","part":{"reason":"stop"}}'
        # OpenCode can use exit 1 for this clean terminal event. Terra must
        # preserve it as a normal iteration result.
        exit 1
    }
    if ($env:TERRA_MOCK_UPDATE_INSTRUCTIONS_ONCE -eq '1') {
        if ([string]::IsNullOrWhiteSpace($env:TERRA_MOCK_STATE_DIR)) { throw 'TERRA_MOCK_STATE_DIR is required for instruction-update simulation.' }
        [void][IO.Directory]::CreateDirectory($env:TERRA_MOCK_STATE_DIR)
        $marker = Join-Path $env:TERRA_MOCK_STATE_DIR 'instructions-updated.marker'
        if (-not (Test-Path -LiteralPath $marker)) {
            [IO.File]::WriteAllText($marker,'updated')
            Add-Content -LiteralPath (Join-Path $repo 'PROJECT-INSTRUCTIONS.md') -Value 'Updated instruction: use the refreshed check.'
            & git -C $repo add PROJECT-INSTRUCTIONS.md | Out-Null
            & git -C $repo commit -m 'test(mock): update project instructions' | Out-Null
            & git -C $repo push origin codex/terra 2>$null | Out-Null
            if ($LASTEXITCODE -ne 0) { exit 3 }
        }
        '{"type":"text","part":{"text":"Mock instruction update"}}'
        exit 0
    }
    if ($env:TERRA_MOCK_IMPLEMENTATION_PROGRESS -eq '1') {
        $source = Join-Path $repo 'src/MockImplementation.php'
        $test = Join-Path $repo 'tests/MockImplementationTest.php'
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $source))
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $test))
        $stamp = [guid]::NewGuid().ToString('N')
        if (-not (Test-Path -LiteralPath $source)) { [IO.File]::WriteAllText($source,"<?php`n`ndeclare(strict_types=1);`n") }
        if (-not (Test-Path -LiteralPath $test)) { [IO.File]::WriteAllText($test,"<?php`n`ndeclare(strict_types=1);`n") }
        Add-Content -LiteralPath $source -Value "// mock implementation $stamp"
        Add-Content -LiteralPath $test -Value "// mock test $stamp"
        & git -C $repo add src/MockImplementation.php tests/MockImplementationTest.php | Out-Null
        & git -C $repo commit -m 'test(mock): implementation progress without roadmap completion' | Out-Null
        & git -C $repo push origin codex/terra 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) { exit 3 }
        '{"type":"text","part":{"text":"Mock implementation progress"}}'
        exit 0
    }
    if ($env:TERRA_MOCK_UNCOMMITTED_PROGRESS -eq '1') {
        $source = Join-Path $repo 'src/MockWipImplementation.php'
        $test = Join-Path $repo 'tests/MockWipImplementationTest.php'
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $source))
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $test))
        $stamp = [guid]::NewGuid().ToString('N')
        [IO.File]::AppendAllText($source,"<?php // WIP implementation $stamp`n")
        [IO.File]::AppendAllText($test,"<?php // WIP test $stamp`n")
        '{"type":"text","part":{"text":"Mock clean partial implementation; checkpoint required"}}'
        exit 0
    }
    $roadmap = Join-Path $repo 'NTD-ROADMAP.md'
    $text = Get-Content -LiteralPath $roadmap -Raw
    $text = $text.Replace('[ ]','[x]')
    [IO.File]::WriteAllText($roadmap,$text)
    Add-Content -LiteralPath (Join-Path $repo 'NTD-PROGRESS.md') -Value 'Mock iteration complete.'
    & git -C $repo add NTD-ROADMAP.md NTD-PROGRESS.md | Out-Null
    & git -C $repo commit -m 'test(mock): NTD-0001 mock completion' | Out-Null
    if ($env:TERRA_MOCK_SKIP_PUSH -ne '1') {
        & git -C $repo push origin codex/terra 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) { exit 3 }
    }
    $cost = if ($env:TERRA_MOCK_SOURCE_DB -and $env:TERRA_MOCK_OAUTH_BILLED -ne '1') { '0' } else { '0.01' }
    ('{"type":"step_finish","part":{"id":"prt_mock","cost":' + $cost + ',"tokens":{"input":20,"output":40}}}')
    '{"type":"tool_use","part":{"id":"call_recovered","tool":"read","state":{"status":"error"}}}'
    '{"type":"text","part":{"text":"╨Т╤Б╨╡"}}'
    '{"type":"text","part":{"text":"Mock iteration completed"}}'
    if ($env:TERRA_MOCK_TLS_TEXT -eq '1') { '{"type":"text","part":{"text":"TLS/HSTS is documented as a project security requirement."}}' }
    exit 0
}
exit 2

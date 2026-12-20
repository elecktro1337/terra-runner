Set-StrictMode -Version Latest

$script:taskId = '[A-Z][A-Z0-9_-]*-\d{2,}'

function Read-TerraRoadmap([string]$Text, [string]$TaskIdPattern = '') {
    $lines = $Text -split '\r?\n'
    $tasks = [ordered]@{}
    $parents = [Collections.Generic.List[object]]::new()
    $current = $null
    $fence = ''
    for ($index = 0; $index -lt $lines.Count; $index++) {
        $line = $lines[$index]
        $fenceMatch = [regex]::Match($line, '^\s*(`{3,}|~{3,})')
        if ($fenceMatch.Success) {
            if (-not $fence) { $fence = $fenceMatch.Value.Trim()[0] }
            elseif ($fenceMatch.Value.Trim()[0] -eq $fence) { $fence = '' }
            continue
        }
        if ($fence) { continue }
        if ($line -match '^\s*#') { $parents.Clear(); $current = $null; continue }
        $item = [regex]::Match($line, '^(?<indent>[ \t]*)-\s*\[(?<done>[ xX])\]\s*(?<title>.*)$')
        if ($item.Success) {
            $current = $null
            $indent = $item.Groups['indent'].Value.Replace("`t", '    ').Length
            while ($parents.Count -and $parents[$parents.Count - 1].Indent -ge $indent) { $parents.RemoveAt($parents.Count - 1) }
            if ($line -match '(?i)\*\*HUM-\d{4,}\s+\[human\]\*\*' -or ($TaskIdPattern -and $line -notmatch $TaskIdPattern)) { continue }
            $idMatch = [regex]::Match($item.Groups['title'].Value, "(?i)\b$script:taskId\b")
            if (-not $idMatch.Success) { continue }
            $id = $idMatch.Value.ToUpperInvariant()
            if ($tasks.Contains($id)) { throw "Duplicate roadmap task ID: $id" }
            $current = [pscustomobject]@{
                Id=$id; Title=$item.Groups['title'].Value.Trim(); Done=($item.Groups['done'].Value -ne ' ')
                Indent=$indent; Line=$index; End=$index + 1; Mode=''; Dependencies=@(); Children=[Collections.Generic.List[string]]::new()
            }
            if ($parents.Count) { $parents[$parents.Count - 1].Children.Add($id) }
            $tasks[$id] = $current
            $parents.Add($current)
            continue
        }
        if ($null -eq $current -or -not $line.Trim()) { continue }
        $metadata = $line.Trim() -replace '^[-*]\s+', '' -replace '\*\*', ''
        if ($metadata -match '^Depends on:\s*(.*)$') {
            $value = $Matches[1].Trim()
            if ($value -notin @('','none','-','—')) {
                $ids = @([regex]::Matches($value, "(?i)\b$script:taskId\b") | ForEach-Object { $_.Value.ToUpperInvariant() })
                if (-not $ids.Count) { throw "Invalid Depends on metadata for $($current.Id)." }
                $current.Dependencies += $ids
            }
            $current.End = $index + 1
        } elseif ($metadata -match '^Mode:\s*`?([a-z-]+)') {
            $current.Mode = $Matches[1].ToLowerInvariant()
            $current.End = $index + 1
        } elseif ($line -match '^\s+' -and $Matches[0].Length -gt $current.Indent) {
            $current.End = $index + 1
        } else { $current = $null; $parents.Clear() }
    }
    return [pscustomobject]@{ Text=$Text; Lines=$lines; Tasks=$tasks }
}

function Get-TerraRoadmapAvailability($Roadmap, [bool]$AllowInteractive) {
    $ready = [Collections.Generic.List[object]]::new()
    $blocked = [Collections.Generic.List[string]]::new()
    foreach ($task in $Roadmap.Tasks.Values) {
        if ($task.Done) { continue }
        $reasons = [Collections.Generic.List[string]]::new()
        if ($task.Mode -eq 'interactive' -and -not $AllowInteractive) { $reasons.Add('interactive window not allowed') }
        foreach ($id in @($task.Dependencies) + @($task.Children.ToArray()) | Select-Object -Unique) {
            if (-not $Roadmap.Tasks.Contains($id)) { $reasons.Add("missing dependency $id") }
            elseif (-not $Roadmap.Tasks[$id].Done) { $reasons.Add("waiting for $id") }
        }
        if ($reasons.Count) { $blocked.Add("$($task.Id): $($reasons -join ', ')") }
        else { $ready.Add($task) }
    }
    return [pscustomobject]@{ Ready=$ready.ToArray(); Blocked=$blocked.ToArray() }
}

function Assert-TerraDependencyGraph($Tasks, [string]$Id, $Visiting, $Verified) {
    if ($Verified.Contains($Id) -or -not $Tasks.Contains($Id) -or $Tasks[$Id].Done) { return }
    if (-not $Visiting.Add($Id)) { throw "Roadmap dependency cycle at $Id." }
    $task = $Tasks[$Id]
    foreach ($dependency in @($task.Dependencies) + @($task.Children.ToArray())) {
        Assert-TerraDependencyGraph $Tasks $dependency $Visiting $Verified
    }
    [void]$Visiting.Remove($Id)
    [void]$Verified.Add($Id)
}

function Add-TerraRoadmapTasks($Roadmap, $Tasks, [string]$TaskIdPattern = '', [string]$ParentId = '') {
    if ($Tasks -isnot [array] -or $Tasks.Count -lt 1 -or $Tasks.Count -gt 100) { throw 'Expected an array of 1–100 tasks.' }
    $indent = ''
    if ($ParentId) {
        if ($Tasks.Count -lt 2 -or $Tasks.Count -gt 4 -or -not $Roadmap.Tasks.Contains($ParentId)) { throw 'A plan requires an existing parent and 2–4 tasks.' }
        $parent = $Roadmap.Tasks[$ParentId]
        if ($parent.Done -or $parent.Children.Count) { throw 'The assigned task already has a plan or is complete.' }
        $indent = ' ' * ($parent.Indent + 2)
    }
    $new = [ordered]@{}
    $lines = [Collections.Generic.List[string]]::new()
    foreach ($task in $Tasks) {
        if ($task -isnot [Collections.IDictionary]) { throw 'Each task must be a JSON object.' }
        $id = [string]$task['id']
        if ($id -cnotmatch "^$script:taskId$" -or $Roadmap.Tasks.Contains($id) -or $new.Contains($id)) { throw 'Each new task needs a unique uppercase roadmap ID.' }
        $title = [string]$task['title']
        if (-not $title.Trim() -or $title.Length -gt 600 -or $title -match '[\x00-\x1f\x7f]') { throw "Task $id needs a single-line title." }
        $mode = [string]$task['mode']
        if ($mode -cnotin @('','auto','interactive')) { throw "Invalid mode for $id." }
        $dependencies = $task['dependsOn']
        if ($null -ne $dependencies -and $dependencies -isnot [array]) { throw "dependsOn must be an array for $id." }
        if ($null -eq $dependencies) { $dependencies = @() }
        foreach ($dependency in $dependencies) {
            if ($dependency -isnot [string] -or $dependency -cnotmatch "^$script:taskId$") { throw "Invalid dependency ID for $id." }
        }
        $new[$id] = $dependencies
        $line = "$indent- [ ] **$id** — $($title.Trim())"
        if ($TaskIdPattern -and $line -notmatch $TaskIdPattern) { throw "Task $id does not match the project's taskIdPattern." }
        $lines.Add($line)
        if ($dependencies.Count) { $lines.Add("$indent  Depends on: $($dependencies -join ', ')") }
        if ($mode -eq 'interactive') { $lines.Add("$indent  Mode: interactive") }
    }
    foreach ($id in $new.Keys) {
        foreach ($dependency in $new[$id]) {
            if (-not ($new.Contains($dependency) -or $Roadmap.Tasks.Contains($dependency))) { throw "Task $id has an unknown dependency: $dependency." }
        }
    }
    $separator = if ($Roadmap.Text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $newline = ($lines.ToArray() -join $separator)
    if ($ParentId) {
        $updated = [Collections.Generic.List[string]]::new()
        $updated.AddRange([string[]]$Roadmap.Lines)
        $updated.InsertRange($Roadmap.Tasks[$ParentId].End, [string[]]$lines.ToArray())
        $text = $updated.ToArray() -join $separator
    } else {
        $headings = [regex]::Matches($Roadmap.Text,'(?m)^#{1,6}[ \t]+[^\r\n]+')
        $heading = if ($headings.Count -and $headings[$headings.Count - 1].Value.Trim() -eq '## Queued tasks') { '' }
            else { '## Queued tasks' + $separator + $separator }
        $text = $Roadmap.Text.TrimEnd("`r","`n") + $separator + $separator + $heading + $newline + $separator
    }
    $candidate = Read-TerraRoadmap $text $TaskIdPattern
    $visiting = [Collections.Generic.HashSet[string]]::new()
    $verified = [Collections.Generic.HashSet[string]]::new()
    if ($ParentId) { Assert-TerraDependencyGraph $candidate.Tasks $ParentId $visiting $verified }
    foreach ($id in $new.Keys) {
        if (-not $candidate.Tasks.Contains($id)) { throw "Task $id could not be read back from the roadmap." }
        if ($ParentId -and -not $candidate.Tasks[$ParentId].Children.Contains($id)) { throw "Task $id was not nested under $ParentId." }
        Assert-TerraDependencyGraph $candidate.Tasks $id $visiting $verified
    }
    return $text
}

Export-ModuleMember -Function Read-TerraRoadmap,Get-TerraRoadmapAvailability,Add-TerraRoadmapTasks

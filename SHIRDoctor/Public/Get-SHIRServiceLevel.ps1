function Get-SHIRServiceLevel {
    <#
    .SYNOPSIS
    Check expected pipeline outcomes using factory observations updated in a UTC day.
    .EXAMPLE
    Get-SHIRServiceLevel $report.Pipeline @(@{name='Send';expectedRuns=1})
    #>
    param([AllowNull()]$Pipeline, [Parameter(Mandatory)][array]$Schedule)
    Assert-SHIRSchedule $Schedule
    # Older callers can supply a midnight start only or evaluate non-deadline
    # targets on observations without window metadata. Validate any supplied bounds.
    $day = ConvertTo-SHIRUtcDate $Pipeline.WindowStart
    $end = ConvertTo-SHIRUtcDate $Pipeline.WindowEnd
    $invalid = $false
    if ($null -ne $Pipeline.WindowStart -or $null -ne $Pipeline.WindowEnd) {
        $invalid = !$day -or $day.TimeOfDay.Ticks -ne 0 -or $day -ge [datetime]::UtcNow.Date -or
            ($null -ne $Pipeline.WindowEnd -and $end -ne $day.AddDays(1))
        if (!$invalid) { $end = $day.AddDays(1) }
    }
    # Legacy standalone schedule objects also use scalar integer run IDs.
    $idTypes = [string], [guid], [int], [long]
    $byId = @{}
    $counts = @{}
    # Scan factory history once, even when many pipelines have daily targets.
    $byPipeline = @{}
    foreach ($target in $Schedule) { $byPipeline[$target.name] = [Collections.Generic.List[object]]::new() }
    foreach ($run in $Pipeline.ObservedRuns) {
        if ($null -eq $run.RunId -or $run.RunId.GetType() -notin $idTypes -or
            [string]$run.RunId -cnotmatch '\A[A-Za-z0-9_-]{1,128}\z' -or $byId.ContainsKey([string]$run.RunId)) { $invalid = $true }
        else { $byId[[string]$run.RunId] = $run }
        if ($run.Status -is [string]) { $counts[$run.Status]++ }
        if ($run.Pipeline -isnot [string] -or !$run.Pipeline.Trim()) { $invalid = $true; continue }
        $bucket = $byPipeline[$run.Pipeline]
        if ($null -ne $bucket) { $bucket.Add($run) }
    }
    if (!(Test-SHIRRunCount $Pipeline $counts -AllowMissing)) { $invalid = $true }

    $deliveries = @{}
    $invalidCopies = $false
    if ($Schedule.minimumFilesWritten) {
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($copy in $Pipeline.Copies) {
            $id = [string]$copy.RunId
            if ($null -eq $copy.RunId -or $copy.RunId.GetType() -notin $idTypes -or
                !(Test-SHIRCopyEvidence $copy $byId[$id] $seen)) {
                $invalidCopies = $true
                continue
            }
            if ('Succeeded'.Equals($copy.Status) -and 'Delivery'.Equals($copy.Role)) {
                if (!$deliveries.ContainsKey($id)) { $deliveries[$id] = [Collections.Generic.List[object]]::new() }
                $deliveries[$id].Add($copy)
            }
        }
    }
    foreach ($item in $Schedule) {
        $runs = $byPipeline[$item.name]
        $unknown = $invalid -or !$Pipeline -or $Pipeline.Incomplete -or $null -eq $Pipeline.ObservedRuns -or ($item.deadlineUtc -and !$day)
        if ($item.minimumFilesWritten -and $invalidCopies) { $unknown = $true }
        $late = $slow = $failed = $short = $false
        foreach ($run in $runs) {
            if ($run.Status -isnot [string] -or [array]::IndexOf($script:shirRunStates, $run.Status) -lt 0) { $unknown = $true; continue }
            $begin = ConvertTo-SHIRUtcDate $run.Start
            $finish = ConvertTo-SHIRUtcDate $run.End
            if ($end -and ($begin -ge $end -or $finish -ge $end)) { $unknown = $true; continue }
            if ($run.Status -cin 'Failed', 'Cancelled') { $failed = $true; continue }
            if ($run.Status -cne 'Succeeded' -or !$begin -or !$finish -or $finish -lt $begin) {
                $unknown = $true
                continue
            }
            $elapsed = ($finish - $begin).TotalMinutes
            if ($item.deadlineUtc -and !$unknown -and $finish -gt $day.Add([timespan]::ParseExact($item.deadlineUtc, 'hh\:mm', $null))) { $late = $true }
            if ($item.maximumDurationMinutes -and $elapsed -gt $item.maximumDurationMinutes) { $slow = $true }
            if ($item.minimumFilesWritten) {
                $writes = $deliveries[[string]$run.RunId]
                if (!$writes -or @($writes | Where-Object { !(Test-SHIRMeasurement $_.FilesWritten -Whole) }).Count) { $unknown = $true }
                elseif (($writes | Measure-Object FilesWritten -Sum).Sum -lt $item.minimumFilesWritten) { $short = $true }
            }
        }
        $state = if ($unknown) { 'Unknown' } elseif ($failed) { 'Failed' } elseif ($runs.Count -lt $item.expectedRuns) { 'Missing' }
        elseif ($late) { 'Late' } elseif ($slow) { 'TooSlow' } elseif ($short) { 'TooFewFiles' } else { 'Met' }
        [pscustomobject]@{
            Pipeline = $item.name
            Expected = $item.expectedRuns
            Observed = $runs.Count
            State    = $state
        }
    }
}

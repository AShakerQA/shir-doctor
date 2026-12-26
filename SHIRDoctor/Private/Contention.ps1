function Get-SHIRContention($Report, $Cache) {
    $changes = @{}
    $skipped = 0
    $intervals = [Collections.Generic.List[object]]::new()
    foreach ($copy in $Report.Pipeline.Copies) {
        $start = ConvertTo-SHIRUtcDate $copy.StartUtc
        $end = ConvertTo-SHIRUtcDate $copy.EndUtc
        if ($null -eq $start -or $null -eq $end) { $skipped++; continue }
        if ($start -lt $Report.StartUtc) { $start = $Report.StartUtc }
        if ($end -gt $Report.EndUtc) { $end = $Report.EndUtc }
        if ($end -le $start) { $skipped++; continue }
        $intervals.Add(@{Start=$start; End=$end; Pipeline=$copy.Pipeline})
        foreach ($point in $start, $end) {
            if ($point -eq $start) { $changes[$point]++ } else { $changes[$point]-- }
        }
    }
    $count = $peak = $overlap = 0
    $first = $last = $names = $null
    foreach ($time in $changes.Keys | Sort-Object) {
        if ($count -gt 1) { $overlap += ($time - $last).TotalSeconds }
        $count += $changes[$time]
        if ($count -gt $peak) { $peak = $count; $first = $time }
        $last = $time
    }
    $cpu = $queue = $null
    if ($first) {
        $minute = Get-SHIRMinute $first
        $cpu = ($Cache['Percentage CPU'] ?? @{})[$minute]
        $queue = ($Cache['QueueLength'] ?? @{})[$minute]
        $names = @(foreach ($interval in $intervals) {
                if ($interval.Start -le $first -and $interval.End -gt $first) { $interval.Pipeline }
            }) | Sort-Object -Unique
    }
    [pscustomobject]@{
        Peak           = $(if ($first) { $peak })
        FirstPeakUtc   = $first
        Pipelines      = $names -join ', '
        OverlapSeconds = $(if ($first) { $overlap })
        Skipped        = $skipped
        QueueAtPeak    = $queue
        VMCPUAtPeak    = $cpu
    }
}

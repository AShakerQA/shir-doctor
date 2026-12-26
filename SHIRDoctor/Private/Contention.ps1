function Get-SHIRContention($Report, $Cache) {
    $changes = @{}
    $skipped = 0
    foreach ($copy in $Report.Pipeline.Copies) {
        if (!$copy.StartUtc -or !$copy.EndUtc) { $skipped++; continue }
        $start = ([datetimeoffset]$copy.StartUtc).UtcDateTime
        $end = ([datetimeoffset]$copy.EndUtc).UtcDateTime
        if ($start -lt $Report.StartUtc) { $start = $Report.StartUtc }
        if ($end -gt $Report.EndUtc) { $end = $Report.EndUtc }
        if ($end -le $start) { $skipped++; continue }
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
        $names = @($Report.Pipeline.Copies | Where-Object {
                $_.StartUtc -and $_.EndUtc -and ([datetimeoffset]$_.StartUtc).UtcDateTime -le $first -and ([datetimeoffset]$_.EndUtc).UtcDateTime -gt $first
            } | Select-Object -ExpandProperty Pipeline | Sort-Object -Unique)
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

function Get-SHIRTransferAnomaly($Report, $History) {
    if (!$Report.Pipeline -or $Report.Pipeline.Incomplete) { return }
    $index = @{}
    foreach ($day in @($Report) + @($History)) {
        $pipeline = Get-SHIRHistoryPipeline $day
        if (!$pipeline -or $pipeline.Incomplete) { continue }
        $cutoff = ConvertTo-SHIRUtcDate $day.EndUtc
        if (!$cutoff) { continue }
        $stamp = $cutoff.Ticks
        foreach ($copy in $pipeline.Copies) {
            if ($copy.Status -ne 'Succeeded' -or !$copy.Activity) { continue }
            $key = @($copy.Pipeline, $copy.Activity, $copy.Role) -join [char]0
            if (!$index.ContainsKey($key)) { $index[$key] = @{} }
            if (!$index[$key].ContainsKey($stamp)) { $index[$key][$stamp] = [Collections.Generic.List[object]]::new() }
            $index[$key][$stamp].Add($copy)
        }
    }
    $today = (ConvertTo-SHIRUtcDate $Report.EndUtc).Ticks
    if ($null -eq $today) { return }
    foreach ($key in $index.Keys | Sort-Object) {
        $series = $index[$key]
        if (!$series.ContainsKey($today) -or $series.Count -lt 8) { continue }
        $first = $series[$today][0]
        foreach ($metric in 'Bytes', 'FilesWritten', 'Seconds', 'KBps', 'QueueSeconds') {
            $current = $null
            $whole = $metric -in 'Bytes', 'FilesWritten'
            $prior = @(foreach ($stamp in $series.Keys) {
                    $values = @(foreach ($row in $series[$stamp]) {
                            if (Test-SHIRMeasurement $row.$metric -Whole:$whole) { [double]$row.$metric }
                        })
                    if ($values.Count -ne $series[$stamp].Count) { continue }
                    if ($stamp -eq $today) { $current = Get-SHIRMedian $values } else { Get-SHIRMedian $values }
                })
            if ($null -eq $current -or $prior.Count -lt 7) { continue }
            $median = Get-SHIRMedian $prior
            $mad = Get-SHIRMedian @(foreach ($value in $prior) { [math]::Abs($value - $median) })
            $diff = [math]::Abs($current - $median)
            # Match the inclusive percentage boundary used for daily baselines.
            if ($diff -gt 4.4478 * $mad -and $diff -ge (0.20 - 1e-14) * $median) {
                [pscustomobject]@{
                    Pipeline  = $first.Pipeline
                    Activity  = $first.Activity
                    Role      = $first.Role
                    Metric    = $metric
                    Days      = $prior.Count
                    Typical   = $median
                    Current   = $current
                    Direction = $(if ($current -gt $median) { 'Higher' } else { 'Lower' })
                }
            }
        }
    }
}

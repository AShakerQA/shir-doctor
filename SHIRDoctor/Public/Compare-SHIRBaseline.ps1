function Compare-SHIRBaseline {
    <#
    .SYNOPSIS
    Compare a daily report with the preceding seven or thirty UTC days.
    .EXAMPLE
    Compare-SHIRBaseline -Report $today -History $previous -Days 7
    #>
    param(
        [Parameter(Mandatory)]$Report,
        [array]$History,
        [ValidateSet(7, 30)][int]$Days = 7,
        [ValidateRange(1, 1000)][int]$ChangePercent = 20
    )
    if ($Report.Hours -ne 24) { throw 'Daily reports required.' }
    $daysByDate = @{}
    function Test-Summary($row, $day) {
        if (!(Test-SHIRMeasurement $row.Mean)) { return $false }
        if ($row.Name -in 'VMMeanCPU', 'P95CopySeconds', 'FactoryFailures', 'WeightedBytesPerSecond') {
            return $row.Definition -eq 'daily-v1' -and $row.Verified -is [bool] -and $row.Verified -and
                $day.Assessment.Missing -notcontains "$($row.Name) validity"
        }
        $row.Definition -eq 'minute-v1' -and (Test-SHIRHistoryMinute $day $row) -and
        ($row.Name -ne 'AvailableMemory' -or ($row.Min -gt 0 -and $row.Mean -gt 0))
    }
    $end = ConvertTo-SHIRUtcDate $Report.EndUtc
    foreach ($old in $History) {
        if ($old.Runtime -ne $Report.Runtime -or $old.Hours -ne 24 -or $old.Target -ne $Report.Target) { continue }
        if (!(Test-SHIRComparisonProfile $old.ComparisonProfile $Report.ComparisonProfile)) { continue }
        $cutoff = ConvertTo-SHIRUtcDate $old.EndUtc
        if (!$end -or !$cutoff -or $cutoff.TimeOfDay -ne $end.TimeOfDay) { continue }
        $age = ($end - $cutoff).Days
        if ($age -lt 1 -or $age -gt $Days) { continue }
        if ($daysByDate.ContainsKey($age)) { throw 'Duplicate daily report.' }
        $daysByDate[$age] = $old
    }
    foreach ($metric in $Report.Assessment.Summary) {
        $means = @(foreach ($old in $daysByDate.Values) {
                $rows = @($old.Assessment.Summary | Where-Object Name -EQ $metric.Name)
                if ($rows.Count -eq 1 -and (Test-Summary $rows[0] $old)) { $rows[0].Mean }
            })
        $baseline = $null
        $change = $null
        $median = $mad = $outlier = $null
        $state = 'Unknown'
        if ($means.Count -eq $Days -and (Test-Summary $metric $Report)) {
            $median = Get-SHIRMedian $means
            $mad = Get-SHIRMedian @($means | ForEach-Object { [math]::Abs($_ - $median) })
            $delta = [math]::Abs($metric.Mean - $median)
            # Allow only floating-point noise from up to 30 summed daily measurements.
            $outlier = ($delta -gt 3 * 1.4826 * $mad -and $delta -ge $median * ($ChangePercent / 100.0 - 1e-14))
            $baseline = ($means | Measure-Object -Average).Average
            if ($baseline -gt 0) {
                # Compare the original measurement with the threshold. Round only the displayed change.
                $difference = ([double]$metric.Mean - $baseline) / $baseline
                $direction = if ($metric.Name -in 'AvailableMemory', 'AvailableNodeNumber', 'WeightedBytesPerSecond') { -1.0 } else { 1.0 }
                $state = if ($direction * $difference -ge $ChangePercent / 100.0 - 1e-14) { 'Regression' } else { 'Stable' }
                $change = [math]::Round(100.0 * $difference, 2)
            }
            else { $state = 'ZeroBaseline' }
        }
        [pscustomobject]@{
            Median        = $median
            MAD           = $mad
            Outlier       = $outlier
            Name          = $metric.Name
            Current       = $metric.Mean
            Days          = $means.Count
            Baseline      = $baseline
            ChangePercent = $change
            State         = $state
        }
    }
}

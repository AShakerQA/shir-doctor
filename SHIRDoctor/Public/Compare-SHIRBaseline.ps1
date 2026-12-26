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
    function Test-Summary($row, $assessment) {
        $compatible = if ($row.Name -in 'VMMeanCPU', 'P95CopySeconds', 'FactoryFailures', 'WeightedBytesPerSecond') {
            $row.Definition -eq 'daily-v1'
        }
        else {
            $row.Definition -eq 'minute-v1' -and $row.Samples -ge (Get-SHIRMinimumSampleCount 24) -and $row.Samples -le 1440
        }
        $row.Verified -eq $true -and $compatible -and $null -ne $row.Mean -and
        [double]::IsFinite($row.Mean) -and $row.Mean -ge 0 -and
        ($row.Name -ne 'AvailableMemory' -or ($row.Min -gt 0 -and $row.Mean -gt 0)) -and
        $assessment.Missing -notcontains "$($row.Name) validity"
    }
    foreach ($old in $History) {
        if ($old.Runtime -ne $Report.Runtime -or $old.Hours -ne 24 -or $old.Target -ne $Report.Target) { continue }
        $age = (([datetimeoffset]$Report.EndUtc).UtcDateTime.Date - ([datetimeoffset]$old.EndUtc).UtcDateTime.Date).Days
        if ($age -lt 1 -or $age -gt $Days) { continue }
        if ($daysByDate.ContainsKey($age)) { throw 'Duplicate daily report.' }
        $daysByDate[$age] = $old
    }
    foreach ($metric in $Report.Assessment.Summary) {
        $means = @(foreach ($old in $daysByDate.Values) {
                $rows = @($old.Assessment.Summary | Where-Object Name -EQ $metric.Name)
                if ($rows.Count -eq 1 -and (Test-Summary $rows[0] $old.Assessment)) { $rows[0].Mean }
            })
        $baseline = $null
        $change = $null
        $median = $mad = $outlier = $null
        $state = 'Unknown'
        if ($means.Count -eq $Days -and (Test-Summary $metric $Report.Assessment)) {
            $median = Get-SHIRMedian $means
            $mad = Get-SHIRMedian @($means | ForEach-Object { [math]::Abs($_ - $median) })
            $delta = [math]::Abs($metric.Mean - $median)
            $outlier = ($delta -gt 3 * 1.4826 * $mad -and $delta -ge $median * $ChangePercent / 100)
            $baseline = ($means | Measure-Object -Average).Average
            if ($baseline -gt 0) {
                $change = [math]::Round(100 * ($metric.Mean - $baseline) / $baseline, 2)
                $direction = if ($metric.Name -in 'AvailableMemory', 'AvailableNodeNumber', 'WeightedBytesPerSecond') { -1 } else { 1 }
                $state = if ($direction * $change -ge $ChangePercent) { 'Regression' } else { 'Stable' }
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

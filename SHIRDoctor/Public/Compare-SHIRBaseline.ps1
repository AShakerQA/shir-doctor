function Compare-SHIRBaseline {
    <#
    .SYNOPSIS
    Compare a daily report with the preceding seven or thirty UTC days.
    .EXAMPLE
    Compare-SHIRBaseline -Report $today -History $previous -Days 7
    #>
    param([Parameter(Mandatory)]$Report,[array]$History,[ValidateSet(7,30)][int]$Days=7,
        [ValidateRange(1,1000)][int]$ChangePercent=20)
    if ($Report.Hours -ne 24) { throw 'Daily reports required.' }
    $daysByDate = @{}
    foreach ($old in $History) {
        if ($old.Runtime -ne $Report.Runtime -or $old.Hours -ne 24 -or $old.Target -ne $Report.Target) { continue }
        $age = (([datetime]$Report.EndUtc).Date - ([datetime]$old.EndUtc).Date).Days
        if ($age -lt 1 -or $age -gt $Days) { continue }
        if ($daysByDate.ContainsKey($age)) { throw 'Duplicate daily report.' }
        $daysByDate[$age] = $old
    }
    foreach ($metric in $Report.Assessment.Summary) {
        $means = @(foreach ($old in $daysByDate.Values) {
            $old.Assessment.Summary | Where-Object { $_.Name -eq $metric.Name -and $_.Samples -ge 1368 -and $null -ne $_.Mean } | ForEach-Object Mean
        })
        $baseline = $null
        $change = $null
        $state = 'Unknown'
        if ($means.Count -eq $Days -and $metric.Samples -ge 1368 -and $null -ne $metric.Mean) {
            $baseline = ($means | Measure-Object -Average).Average
            if ($baseline -gt 0) {
                $change = [math]::Round(100 * ($metric.Mean - $baseline) / $baseline,2)
                $direction = if ($metric.Name -in 'AvailableMemory','AvailableNodeNumber') {-1} else {1}
                $state = if ($direction*$change -ge $ChangePercent) {'Regression'} else {'Stable'}
            } else { $state = 'ZeroBaseline' }
        }
        [pscustomobject]@{Name=$metric.Name;Days=$means.Count;Baseline=$baseline;ChangePercent=$change;State=$state}
    }
}

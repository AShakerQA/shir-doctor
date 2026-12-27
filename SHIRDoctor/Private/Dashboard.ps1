function Get-SHIRDailyCPU($Day, $Report, [switch]$Peak) {
    $vm = $Day.VM
    if (!$vm -or $Day.VMName -ne $Report.VMName -or $Day.VMResourceGroup -ne $Report.VMResourceGroup -or
        !(Test-SHIRMeasurement $vm.CPUSamples -Whole) -or $vm.CPUSamples -lt (Get-SHIRMinimumSampleCount 24) -or
        $vm.CPUSamples -gt 1440 -or $vm.CollectionErrors.Metric -contains 'Percentage CPU') { return }
    if ($Day.Schema -eq 2 -and (!(Test-SHIRMeasurement $vm.PeakCPU) -or $vm.PeakCPU -gt 100 -or
        !(Test-SHIRVMCPUProfile $vm))) { return }
    $field = if ($Peak) { 'PeakCPU' } else { 'AverageCPU' }
    $value = $vm.$field
    if ((Test-SHIRMeasurement $value) -and $value -le 100) { $value }
}

function Get-SHIRDailyWritesGiB($Pipeline) {
    if ($Pipeline -and !$Pipeline.Incomplete -and (Test-SHIRMeasurement $Pipeline.CopiesWithBytes -Whole) -and
        (Test-SHIRMeasurement $Pipeline.SuccessfulCopies -Whole) -and $Pipeline.CopiesWithBytes -eq $Pipeline.SuccessfulCopies -and
        (Test-SHIRMeasurement $Pipeline.SuccessfulCopyBytes -Whole)) { $Pipeline.SuccessfulCopyBytes / 1GB }
}

function Get-SHIRDashboard($Report, $History, $Days) {
    $end = ConvertTo-SHIRUtcDate $Report.EndUtc
    if (!$end) { return }
    $index = @{}
    foreach ($old in @($Report) + @($History)) {
        if ($old.Target -ne $Report.Target -or $old.Runtime -ne $Report.Runtime -or $old.Hours -ne 24) { continue }
        $cutoff = ConvertTo-SHIRUtcDate $old.EndUtc
        if ($cutoff) { $index[$cutoff] = $old }
    }
    $rows = @(foreach ($age in $Days..0) {
            $stamp = $end.AddDays(-$age)
            $day = $index[$stamp]
            $p = Get-SHIRHistoryPipeline $day
            $queue = @($day.Hourly | Where-Object Name -EQ QueueLength)
            $codes = @($day.Findings.RuleId | Where-Object { $_ -and ($p -or $_ -notin 'ADF001','ADF002') } | Sort-Object -Unique)
            [pscustomobject]@{
                StartUtc     = $stamp.AddDays(-1)
                Available    = [bool]$day
                CPU          = Get-SHIRDailyCPU $day $Report
                Availability = $(if ((Test-SHIRMeasurement $day.Availability.ObservedPercent) -and $day.Availability.ObservedPercent -le 100) { $day.Availability.ObservedPercent })
                Success      = $(if ((Test-SHIRMeasurement $p.SuccessPercent) -and $p.SuccessPercent -le 100) { $p.SuccessPercent })
                GiB          = Get-SHIRDailyWritesGiB $p
                Rate         = $(if ($p -and !$p.Incomplete -and (Test-SHIRMeasurement $p.WeightedBytesPerSecond)) { $p.WeightedBytesPerSecond / 1MB })
                Queue        = @(foreach ($hour in $queue) { if ($hour.Samples -eq 60) { $hour.Mean } else { $null } })
                Rules        = $codes
            }
        })
    $changes = foreach ($field in 'CPU', 'Availability', 'Success', 'GiB', 'Rate') {
        $now = $rows[-1].$field
        $delta = @{}
        foreach ($lag in 1, 7) {
            $old = $rows[-1 - $lag].$field
            if ($null -ne $now -and $null -ne $old) { $delta[$lag] = $now - $old }
        }
        [pscustomobject]@{
            Metric  = $field
            Current = $now
            Day     = $delta[1]
            Week    = $delta[7]
        }
    }
    [pscustomobject]@{
        Rows      = $rows
        Changes   = $changes
        Recurring = @($rows.Rules | Group-Object | Where-Object Count -GT 1 | Select-Object Name, Count)
    }
}

function ConvertTo-SHIRHeatmap($Rows) {
    '<div class="table heatmap"><h3>Mean queue by hour</h3><p>Hours since each UTC start. A dash means incomplete coverage.</p><div class="scroll" tabindex="0" role="region" aria-label="Hourly queue means"><table><thead><tr><th scope="col">Start UTC</th>'
    foreach ($i in 0..23) { "<th scope='col'>+$i</th>" }
    '</tr></thead><tbody>'
    foreach ($row in $Rows) {
        $stamp = ConvertTo-SHIRUtcDate $row.StartUtc
        if (!$stamp) { continue }
        "<tr><th scope='row'>$($stamp.ToString('MM-dd HH:mm', [cultureinfo]::InvariantCulture))</th>"
        foreach ($i in 0..23) {
            $v = $row.Queue[$i]
            if ($null -eq $v) { '<td>&mdash;</td>'; continue }
            $colour = if ($v -ge 1) { '#ffce8f' } elseif ($v -gt 0) { '#b4ede6' } else { '#eef3f6' }
            "<td style='background:$colour'>$(([double]$v).ToString('G4',[cultureinfo]::InvariantCulture))</td>"
        }
        '</tr>'
    }
    '</tbody></table></div></div>'
}

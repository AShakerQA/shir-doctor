function Get-SHIRDashboard($Report, $History, $Days) {
    $end = ([datetimeoffset]$Report.EndUtc).UtcDateTime
    $index = @{}
    foreach ($old in @($Report) + @($History)) {
        if ($old.Target -ne $Report.Target -or $old.Runtime -ne $Report.Runtime -or $old.Hours -ne 24) { continue }
        $index[([datetimeoffset]$old.EndUtc).UtcDateTime] = $old
    }
    $rows = @(foreach ($age in $Days..0) {
            $stamp = $end.AddDays(-$age)
            $day = $index[$stamp]
            $p = $day.Pipeline
            $queue = @($day.Hourly | Where-Object Name -EQ QueueLength)
            $codes = @($day.Findings.RuleId | Where-Object { $_ } | Sort-Object -Unique)
            [pscustomobject]@{
                StartUtc     = $stamp.AddDays(-1)
                Available    = [bool]$day
                CPU          = $(if ($day.VM.CPUSamples -ge (Get-SHIRMinimumSampleCount 24)) { $day.VM.AverageCPU })
                Availability = $day.Availability.ObservedPercent
                Success      = $p.SuccessPercent
                GiB          = $(if ($p -and !$p.Incomplete -and $p.CopiesWithBytes -eq $p.SuccessfulCopies -and $null -ne $p.SuccessfulCopyBytes) { $p.SuccessfulCopyBytes / 1GB })
                Rate         = $(if ($p -and !$p.Incomplete -and $null -ne $p.WeightedBytesPerSecond) { $p.WeightedBytesPerSecond / 1MB })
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
        "<tr><th scope='row'>$(([datetimeoffset]$row.StartUtc).UtcDateTime.ToString('MM-dd HH:mm', [cultureinfo]::InvariantCulture))</th>"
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

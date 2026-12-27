function Get-SHIRDailyCPU($Day, $Report, [switch]$Peak) {
    $vm = $Day.VM
    if (!$vm -or $Day.VMName -ne $Report.VMName -or $Day.VMResourceGroup -ne $Report.VMResourceGroup -or
        !(Test-SHIRMeasurement $vm.CPUSamples -Whole) -or $vm.CPUSamples -lt (Get-SHIRMinimumSampleCount 24) -or
        $vm.CPUSamples -gt 1440 -or $vm.CollectionErrors.Metric -contains 'Percentage CPU') { return }
    if (($Day.Schema -eq 2 -or $null -ne $vm.PeakCPU) -and (!(Test-SHIRMeasurement $vm.PeakCPU) -or $vm.PeakCPU -gt 100 -or
        !(Test-SHIRVMCPUProfile $vm))) { return }
    $field = if ($Peak) { 'PeakCPU' } else { 'AverageCPU' }
    $value = $vm.$field
    if ((Test-SHIRMeasurement $value) -and $value -le 100) { $value }
}

function Get-SHIRDailyWritesGiB($Pipeline) {
    if (!$Pipeline -or $Pipeline.Incomplete -or !(Test-SHIRMeasurement $Pipeline.CopiesWithBytes -Whole) -or
        !(Test-SHIRMeasurement $Pipeline.SuccessfulCopies -Whole) -or $Pipeline.CopiesWithBytes -ne $Pipeline.SuccessfulCopies -or
        !(Test-SHIRMeasurement $Pipeline.SuccessfulCopyBytes -Whole)) { return }
    if ($null -ne $Pipeline.Copies) {
        $bytes = 0.0
        foreach ($copy in $Pipeline.Copies) {
            if ($copy.Status -ne 'Succeeded') { continue }
            if (![SHIRMeasurement]::IsValid($copy.Bytes, $true)) { return }
            $bytes += $copy.Bytes
        }
        if ($bytes -ne $Pipeline.SuccessfulCopyBytes) { return }
    }
    $Pipeline.SuccessfulCopyBytes / 1GB
}

function Get-SHIRDailyRate($Pipeline) {
    $rate = $Pipeline.WeightedBytesPerSecond
    if ($Pipeline.Incomplete -or !(Test-SHIRMeasurement $rate)) { return }
    # Legacy summaries can omit copy detail. When present, only timed writes
    # contribute to the rate, independently of the total volume.
    if ($null -ne $Pipeline.Copies) {
        $bytes = $seconds = 0.0
        $timed = 0
        foreach ($copy in $Pipeline.Copies) {
            if ($copy.Status -ne 'Succeeded' -or $null -eq $copy.Seconds -or $null -eq $copy.Bytes) { continue }
            if (![SHIRMeasurement]::IsValid($copy.Seconds, $false) -or ![SHIRMeasurement]::IsValid($copy.Bytes, $true)) { return }
            if (!$copy.Seconds) { continue }
            $timed++
            $bytes += $copy.Bytes
            $seconds += $copy.Seconds
        }
        if ($null -ne $Pipeline.TimedCopies -and (!(Test-SHIRMeasurement $Pipeline.TimedCopies -Whole) -or
            $Pipeline.TimedCopies -ne $timed)) { return }
        if (!$timed -or [math]::Abs($bytes / $seconds - $rate) -gt $rate * 1e-12) { return }
    }
    $rate
}

function Get-SHIRDailySuccess($Pipeline) {
    $percent = $Pipeline.SuccessPercent
    if (!(Test-SHIRMeasurement $percent) -or $percent -gt 100) { return }
    $good = $Pipeline.FactorySucceeded
    $bad = $Pipeline.FactoryFailures
    if ($null -ne $good -or $null -ne $bad) {
        if (!(Test-SHIRMeasurement $good -Whole) -or !(Test-SHIRMeasurement $bad -Whole) -or
            !($good + $bad) -or [math]::Round(100.0 * $good / ($good + $bad), 2) -ne $percent) { return }
    }
    $percent
}

function Test-SHIRAvailabilityRange($Row, $Availability) {
    if (!(Test-SHIRMetricRange $Row 1440)) { return $false }
    $online = $Availability.OnlineMinutes
    $mixed = $Availability.MixedMinutes
    $zero = $Availability.ZeroMinutes
    if ($Row.Samples -ne $online + $mixed + $zero) { return $false }

    # Zero, mixed (0 < value < 1) and online minutes occupy disjoint
    # ranges. Both observed endpoints must be in the right categories.
    $min = [double]$Row.Min
    $max = [double]$Row.Max
    if (($min -eq 0) -ne ($zero -gt 0) -or ($min -lt 1) -ne ($zero + $mixed -gt 0) -or
        ($max -ge 1) -ne ($online -gt 0) -or ($max -gt 0) -ne ($online + $mixed -gt 0)) { return $false }

    # Bound each category separately and reserve one reading for each
    # extremum. Zero minutes contribute nothing to either sum.
    $onlineFloor = [math]::Max(1.0, $min)
    $mixedCeiling = [math]::Min(1.0, $max)
    $low = $onlineFloor * $online + $min * $mixed
    $high = $max * $online + $mixedCeiling * $mixed
    if ($online) { $low += $max - $onlineFloor }
    elseif ($mixed) { $low += $max - $min }
    if (!$zero) {
        if ($mixed) { $high -= $mixedCeiling - $min }
        else { $high -= $max - $min }
    }
    return Test-SHIRMeanRange $Row.Mean ($low / $Row.Samples) ($high / $Row.Samples)
}

function Test-SHIRAvailabilityBreakdown($Day) {
    # Tiny mixed readings can disappear in a rounded mean. Check independent
    # counts where supplied, without requiring them on older snapshots.
    $a = $Day.Availability
    $zero = $a.ZeroMinutes
    foreach ($key in 'Interruptions', 'LongestZeroMinutes') {
        $value = $a.$key
        if ($null -ne $value -and (!(Test-SHIRMeasurement $value -Whole) -or
            $value -gt $zero -or [bool]$value -ne [bool]$zero)) { return $false }
    }
    if ($null -ne $a.Periods) {
        $sum = $longest = 0
        foreach ($period in $a.Periods) {
            $minutes = $period.Minutes
            if (!(Test-SHIRMeasurement $minutes -Whole) -or !$minutes -or $minutes -gt $zero) { return $false }
            $sum += $minutes
            if ($minutes -gt $longest) { $longest = $minutes }
        }
        if ($sum -ne $zero -or ($null -ne $a.Interruptions -and $a.Interruptions -ne $a.Periods.Count) -or
            ($null -ne $a.LongestZeroMinutes -and $a.LongestZeroMinutes -ne $longest)) { return $false }
    }
    foreach ($score in $Day.Reliability) {
        if ($score.Signal -ne 'NodeAvailability') { continue }
        if ($null -ne $score.Good -and (!(Test-SHIRMeasurement $score.Good -Whole) -or $score.Good -ne $a.OnlineMinutes)) { return $false }
        if ($null -ne $score.Total -and (!(Test-SHIRMeasurement $score.Total -Whole) -or $score.Total -ne $a.OnlineMinutes + $zero)) { return $false }
    }
    return $true
}

function Get-SHIRDailyAvailability($Day) {
    $a = $Day.Availability
    if (!(Test-SHIRMeasurement $a.ObservedPercent) -or $a.ObservedPercent -gt 100) { return }
    if ($Day.Schema -eq 2 -or ($null -ne $a.OnlineMinutes -and $null -ne $a.ZeroMinutes -and
        $null -ne $a.MixedMinutes -and $null -ne $a.UnobservedMinutes)) {
        foreach ($key in 'OnlineMinutes','ZeroMinutes','MixedMinutes','UnobservedMinutes') {
            if (!(Test-SHIRMeasurement $a.$key -Whole)) { return }
        }
        $known = $a.OnlineMinutes + $a.ZeroMinutes
        if (!$known -or $known + $a.MixedMinutes + $a.UnobservedMinutes -ne 1440 -or
            [math]::Round(100.0 * $a.OnlineMinutes / $known, 4) -ne $a.ObservedPercent -or
            !(Test-SHIRAvailabilityBreakdown $Day)) { return }
        $rows = @($Day.Assessment.Summary | Where-Object Name -EQ AvailableNodeNumber)
        if ($rows.Count -gt 1) { return }
        if ($rows.Count -and ($Day.Schema -eq 2 -or ($null -ne $rows[0].Min -and $null -ne $rows[0].Mean -and
            $null -ne $rows[0].Max)) -and !(Test-SHIRAvailabilityRange $rows[0] $a)) { return }
    }
    $a.ObservedPercent
}

function Get-SHIRHourlyQueue($Day, $Start) {
    $values = [object[]]::new(24)
    $seen = @{}
    $position = -1
    foreach ($hour in $Day.Hourly) {
        if ($hour.Name -ne 'QueueLength') { continue }
        $position++
        # Standalone summaries without timestamps historically used array order.
        $slot = $position
        if ($Day.Schema -eq 2 -or $null -ne $hour.StartUtc) {
            $time = ConvertTo-SHIRUtcDate $hour.StartUtc
            if (!$time) { continue }
            $elapsed = $time - $Start
            if ($elapsed.Ticks % [timespan]::TicksPerHour) { continue }
            $slot = [int]$elapsed.TotalHours
        }
        if ($slot -lt 0 -or $slot -ge 24) { continue }
        if ($seen.ContainsKey($slot)) { $values[$slot] = $null; continue }
        $seen[$slot] = $true
        if ((Test-SHIRMeasurement $hour.Samples -Whole) -and $hour.Samples -eq 60 -and
            (Test-SHIRMeasurement $hour.Mean)) { $values[$slot] = $hour.Mean }
    }
    if ($position -lt 0) { return ,@() }
    return ,$values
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
            $rate = Get-SHIRDailyRate $p
            $codes = @($day.Findings.RuleId | Where-Object {
                    $_ -and ($_ -ne 'ADF001' -or $p) -and ($_ -ne 'ADF002' -or ($p -and !$p.Incomplete))
                } | Sort-Object -Unique)
            [pscustomobject]@{
                StartUtc     = $stamp.AddDays(-1)
                Available    = [bool]$day
                CPU          = Get-SHIRDailyCPU $day $Report
                Availability = Get-SHIRDailyAvailability $day
                Success      = Get-SHIRDailySuccess $p
                GiB          = Get-SHIRDailyWritesGiB $p
                Rate         = $(if ($null -ne $rate) { $rate / 1MB })
                Queue        = Get-SHIRHourlyQueue $day $stamp.AddDays(-1)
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
            if (!(Test-SHIRMeasurement $v)) { '<td>&mdash;</td>'; continue }
            $colour = if ($v -ge 1) { '#ffce8f' } elseif ($v -gt 0) { '#b4ede6' } else { '#eef3f6' }
            "<td style='background:$colour'>$(([double]$v).ToString('G4',[cultureinfo]::InvariantCulture))</td>"
        }
        '</tr>'
    }
    '</tbody></table></div></div>'
}

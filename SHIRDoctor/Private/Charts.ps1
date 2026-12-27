function Get-SHIRHourlySeries {
    param($Metrics, $End, $Hours)
    $start = $End.AddHours(-$Hours)
    foreach ($name in 'CpuPercentage', 'AvailableMemory', 'QueueLength') {
        $points = @($Metrics | Where-Object Name -EQ $name | ForEach-Object { $_.Points })
        $series = Get-SHIRValidatedSeries $name $points $start $End
        $groups = $series.Minutes.Keys | Group-Object { [int][math]::Floor(($_ - $start).TotalHours) } -AsHashTable -AsString
        for ($i = 0; $i -lt $Hours; $i++) {
            $values = @(if ($groups) { foreach ($minute in $groups[[string]$i]) { $series.Minutes[$minute] } })
            [pscustomobject]@{
                Name     = $name
                StartUtc = $start.AddHours($i)
                Samples  = $values.Count
                Mean     = $(if ($values.Count) { ($values | Measure-Object -Average).Average })
            }
        }
    }
}

function Resolve-SHIRHourlySeries($Day, $Name) {
    # Place hours on the UTC clock before comparing their weighted mean
    # with the daily range. Never change the caller's stored rows.
    $hours = $Day.Hours
    $end = ConvertTo-SHIRUtcDate $Day.EndUtc
    if (!$end -or !(Test-SHIRMeasurement $hours -Whole) -or $hours -lt 1 -or $hours -gt 168) { return }
    $hours = [int]$hours
    $start = $end.AddHours(-$hours)
    $summary = @($Day.Assessment.Summary | Where-Object Name -EQ $Name)
    $range = $summary.Count -eq 1 -and ($Day.Schema -eq 2 -or $null -ne $summary[0].Min)
    $validSummary = $summary.Count -le 1 -and !(Test-SHIREvidenceConflict $summary) -and
        (!$range -or (Test-SHIRMetricRange $summary[0] ($hours * 60)))
    $consistent = $validSummary
    $rows = [object[]]::new($hours)
    $position = -1
    foreach ($hour in $Day.Hourly) {
        if (!$Name.Equals($hour.Name)) { continue }
        $position++
        # Standalone summaries without timestamps historically used array order.
        $slot = $position
        if ($Day.Schema -eq 2 -or $null -ne $hour.StartUtc) {
            $time = ConvertTo-SHIRUtcDate $hour.StartUtc
            if (!$time) { $consistent = $false; continue }
            $elapsed = $time - $start
            if ($elapsed.Ticks % [timespan]::TicksPerHour) { $consistent = $false; continue }
            $slot = [int]$elapsed.TotalHours
        }
        if ($slot -lt 0 -or $slot -ge $hours) { $consistent = $false; continue }
        if ($rows[$slot]) {
            $rows[$slot].Mean = $rows[$slot].Samples = $null
            $consistent = $false
            continue
        }
        $row = [pscustomobject]@{Name=$Name; StartUtc=$start.AddHours($slot); Samples=$null; Mean=$null}
        $rows[$slot] = $row
        $valid = $validSummary -and (Test-SHIRMeasurement $hour.Samples -Whole) -and $hour.Samples -le 60
        if ($valid -and $hour.Samples) {
            $valid = (Test-SHIRMeasurement $hour.Mean) -and
                ($Name -ne 'CpuPercentage' -or $hour.Mean -le 100) -and
                ($Name -ne 'AvailableMemory' -or $hour.Mean -gt 0) -and
                (!$range -or (Test-SHIRMeanRange $hour.Mean $summary[0].Min $summary[0].Max))
        }
        elseif ($null -ne $hour.Mean) { $valid = $false }
        if (!$valid) { $consistent = $false; continue }
        $row.Mean = $hour.Mean
        $row.Samples = $hour.Samples
    }
    if ($position -lt 0) { return }
    $count = $weighted = 0.0
    $daily = $summary[0]
    $canReachMin = $canReachMax = $false
    $missing = 0
    for ($i = 0; $i -lt $hours; $i++) {
        if (!$rows[$i]) {
            $rows[$i] = [pscustomobject]@{Name=$Name; StartUtc=$start.AddHours($i); Samples=$null; Mean=$null}
            $missing++
        }
        elseif ($rows[$i].Samples) {
            $count += $rows[$i].Samples
            $total = [double]$rows[$i].Mean * $rows[$i].Samples
            $weighted += $total
            if ($consistent -and $range) {
                # An observed maximum must fit in at least one hour when
                # every other sample is at the minimum, and vice versa.
                $others = [double]$rows[$i].Samples - 1
                if ($total -ge ($daily.Max + $others * $daily.Min) * (1 - 1e-10)) { $canReachMax = $true }
                if ($total -le ($daily.Min + $others * $daily.Max) * (1 + 1e-10)) { $canReachMin = $true }
            }
        }
    }
    if ($consistent -and $range) {
        $remaining = $daily.Samples - $count
        # A missing hour may carry either extremum, but the residual sum
        # and count must accommodate every endpoint still to be placed.
        $spread = [double]$daily.Max - $daily.Min
        $needed = 0
        $low = $weighted + $remaining * [double]$daily.Min
        $high = $weighted + $remaining * [double]$daily.Max
        if ($spread -gt 0 -and !$canReachMax) { $needed++; $low += $spread }
        if ($spread -gt 0 -and !$canReachMin) { $needed++; $high -= $spread }
        if ($remaining -lt $needed -or $remaining -gt 60 * $missing -or
            ($daily.Samples -and !(Test-SHIRMeanRange ([double]$daily.Mean * $daily.Samples) $low $high))) {
            # No individual row can be identified as the source of the disagreement.
            $consistent = $false
            foreach ($row in $rows) { $row.Mean = $row.Samples = $null }
        }
    }
    @{Rows = $rows; Consistent = $consistent}
}

function Test-SHIRHourlyEvidence($Report) {
    if ($null -eq $Report.Hourly) { return $true }
    if ($Report.Hourly -isnot [array] -or $Report.Hourly.Count -gt 3 * $Report.Hours) { return $false }
    $names = [string[]]@('CpuPercentage','AvailableMemory','QueueLength')
    foreach ($hour in $Report.Hourly) {
        if ($hour.Name -isnot [string] -or [array]::IndexOf($names, $hour.Name) -lt 0) { return $false }
    }
    foreach ($name in $names) {
        $result = Resolve-SHIRHourlySeries $Report $name
        if ($result -and !$result.Consistent) { return $false }
    }
    return $true
}

function ConvertTo-SHIRChart {
    param($Rows, [string]$Title, $Scale = 1, $Quality)
    $max = ($Rows.Mean | Measure-Object -Maximum).Maximum
    $width = 12 * $Rows.Count
    $label = [Net.WebUtility]::HtmlEncode($Title)
    "<article><h3>$label</h3>"
    if ($Quality -in 'Partial', 'Unreliable', 'Missing') { "<span class='badge warn'>$(Format-SHIRCell $Quality)</span>" }
    if ($null -eq $max) { '<p>No valid observations</p></article>'; return }
    $top = Format-SHIRCell ([double]$max / $Scale)
    "<p>Peak hourly mean $top</p><svg role='img' aria-label='$label hourly means' viewBox='0 0 $width 76' preserveAspectRatio='none'>"
    $x = 0
    foreach ($row in $Rows) {
        $time = (ConvertTo-SHIRUtcDate $row.StartUtc).ToString('MM-dd HH:mm', [cultureinfo]::InvariantCulture)
        if ($null -eq $row.Mean) {
            "<rect x='$x' y='34' width='9' height='3' fill='#a16207'><title>$time UTC unavailable</title></rect>"
        }
        else {
            $h = if ($max -gt 0) { [int](70 * $row.Mean / $max) + 2 } else { 2 }
            $value = Format-SHIRCell ([double]$row.Mean / $Scale)
            "<rect x='$x' y='$(74-$h)' width='9' height='$h' fill='#087976'><title>$time UTC $value ($([int]$row.Samples)/60)</title></rect>"
        }
        $x += 12
    }
    '</svg><div class="axis"><span>Window start</span><span>End</span></div></article>'
}

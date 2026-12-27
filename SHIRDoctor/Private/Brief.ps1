function Get-SHIRPressureRange($Row, [double]$Limit, $Hour) {
    # Express pressure as a positive deviation from the threshold. CPU alone
    # includes equality. Low memory reverses the direction of the comparison.
    $bucket = $Hour ?? $Row
    $n = [int]$bucket.Samples
    if (!$n) { return @{Min=0; Max=0} }
    $low = [double]$Row.Min - $Limit
    $high = [double]$Row.Max - $Limit
    $mean = [double]$bucket.Mean - $Limit
    if ($Row.Name -eq 'AvailableMemory') {
        $low, $high = -$high, -$low
        $mean = -$mean
    }
    $inclusive = $Row.Name -eq 'CpuPercentage'
    if ($low -gt 0 -or ($inclusive -and !$low)) { return @{Min=$n; Max=$n} }
    if ($high -lt 0 -or (!$inclusive -and !$high)) { return @{Min=0; Max=0} }
    # A bucket averaging exactly the threshold at a daily endpoint has
    # every reading there. Equality counts for CPU only.
    if ($Hour -and !$mean) {
        if ($inclusive -and !$high) { return @{Min=$n; Max=$n} }
        if (!$inclusive -and !$low) { return @{Min=0; Max=0} }
    }

    # Reserve each observed extremum once in the daily sum. Each hourly
    # mean has the same bounds but need not include either endpoint.
    $residual = $n * $mean
    $tolerance = $n * [double]$bucket.Mean * 1e-10
    $minimum = 0
    $maximum = $n
    if (!$Hour) {
        $residual -= $low + $high
        $minimum++
        $maximum--
    }
    if ($high -gt 0 -and $residual -gt $tolerance) {
        $minimum += [math]::Ceiling(($residual - $tolerance) / $high)
    }
    if ($low -lt 0 -and $residual -lt -$tolerance) {
        $maximum -= [math]::Ceiling(($residual + $tolerance) / $low)
    }
    @{Min=$minimum; Max=$maximum}
}

function Get-SHIRPressureHourProfile($Day, $Row, $Limit, $DailyRange) {
    $series = Resolve-SHIRHourlySeries $Day $Row.Name
    if ($series -and !$series.Consistent) { return }
    $outside = 60 * ($Day.Hours - 1)
    for ($i = 0; $i -lt $Day.Hours; $i++) {
        $hour = if ($series) { $series.Rows[$i] }
        if ($null -ne $hour.Samples) {
            $range = Get-SHIRPressureRange $Row $Limit $hour
            $range.Fewest = $range.Most = $hour.Samples
            $range
        }
        else {
            # Missing hour detail does not discard known daily bounds.
            @{
                Min = [math]::Max(0.0, $DailyRange.Min - $outside)
                Max = [math]::Min(60.0, $DailyRange.Max)
                Fewest = [math]::Max(0.0, $Row.Samples - $outside)
                Most = [math]::Min(60.0, $Row.Samples)
            }
        }
    }
}

function Test-SHIRPressureHourProfile($Queue, $Signal, $Matched, $Duration) {
    if (!$Queue.Count -or $Signal.Count -ne $Queue.Count) { return $false }
    $least = $most = $suffix = $longest = $possible = 0
    for ($i = 0; $i -lt $Queue.Count; $i++) {
        $q = $Queue[$i]
        $s = $Signal[$i]
        $least += [math]::Max(0.0, $s.Fewest + $q.Fewest - 60)
        $most += [math]::Min([double]$s.Most, [double]$q.Most)
        # Put as few pressured pairs in this hour as possible. Each other
        # minute (including a gap) can end one streak of the claimed length.
        # Any remainder must continue into the next hour.
        $pairs = [math]::Max(0.0, $q.Min + $s.Min - 60)
        $suffix = [math]::Max(0.0, $suffix + $pairs - (60 - $pairs) * $Duration)
        if ($suffix -gt $Duration) { return $false }

        # A streak can cross a whole intervening hour only if all sixty
        # minutes could have had paired pressure.
        $upper = [math]::Min([double]$s.Max, [double]$q.Max)
        $longest = [math]::Max([double]$longest, $possible + $upper)
        $possible = if ($upper -eq 60) { $possible + 60 } else { $upper }
    }
    return $Matched -ge $least -and $Matched -le $most -and $Duration -le $longest
}

function Test-SHIRPressureEvidence($Day, $CPUWarning) {
    # Standalone legacy summaries can carry a state alone. Daily snapshots
    # must support it with verified readings for all three relevant signals.
    if (!(Test-SHIRReportSchema $Day)) { return $false }
    if ($Day.Schema -ne 2) { return $true }
    if (!$Day.Requested.Capacity -or !$Day.ComparisonProfile -or !(Test-SHIRMeasurement $Day.Hours -Whole) -or
        $Day.Hours -lt 1 -or $Day.Hours -gt 168) { return $false }
    if ($null -eq $CPUWarning) {
        try { $CPUWarning = (Get-SHIRGateLimit $Day).CpuPercentage } catch { return $false }
    }
    $metrics = @{}
    foreach ($metric in 'QueueLength','CpuPercentage','AvailableMemory') {
        $readings = @($Day.Assessment.Summary | Where-Object Name -EQ $metric)
        if ($readings.Count -ne 1 -or !(Test-SHIRVerifiedMinute $Day $readings[0] $Day.Hours -CheckPressure)) { return $false }
        $metrics[$metric] = $readings[0]
    }
    $capacity = $Day.Capacity
    $threshold = $capacity.SustainedMinutes
    $minutes = $Day.Hours * 60
    if (!(Test-SHIRMeasurement $threshold -Whole) -or $threshold -lt 1 -or $threshold -gt $minutes -or
        $capacity.Pressure -isnot [array] -or $capacity.Pressure.Count -ne 2) { return $false }

    # Check both intersections against the verified minute counts. Missing rows
    # or impossible durations cannot establish that a pressure episode ended.
    $queue = $metrics.QueueLength
    $minimum = Get-SHIRMinimumSampleCount $Day.Hours
    $queued = Get-SHIRPressureRange $queue 0
    if ($Day.Hourly) { $queueHours = @(Get-SHIRPressureHourProfile $Day $queue 0 $queued) }
    $state = 'NoSustainedPressure'
    foreach ($name in 'CpuPercentage', 'AvailableMemory') {
        $rows = @($capacity.Pressure | Where-Object { $_.Metric -is [string] -and $name.Equals($_.Metric) })
        if ($rows.Count -ne 1) { return $false }
        $signal = $metrics[$name]
        $matched = $rows[0].MatchedMinutes
        $duration = $rows[0].LongestQueuedPressureMinutes
        if (!(Test-SHIRMeasurement $matched -Whole) -or $matched -lt $minimum -or
            $matched -gt $queue.Samples -or $matched -gt $signal.Samples -or
            $matched -lt $queue.Samples + $signal.Samples - $minutes -or
            !(Test-SHIRMeasurement $duration -Whole) -or $duration -gt $matched) { return $false }
        $limit = if ($name -eq 'CpuPercentage') { $CPUWarning } else { 1GB }
        $pressure = Get-SHIRPressureRange $signal $limit
        if ($duration -gt $queued.Max -or $duration -gt $pressure.Max) { return $false }
        # For the smallest possible intersection, put all unqueued and
        # unpressured minutes in different matched slots. Each non-pressure
        # minute or gap can split the remaining pairs into one more streak.
        $pairs = $matched - ($queue.Samples - $queued.Min) - ($signal.Samples - $pressure.Min)
        if ($pairs -gt 0 -and $duration -lt [math]::Ceiling($pairs / ($minutes - $pairs + 1))) { return $false }
        if ($Day.Hourly) {
            $signalHours = @(Get-SHIRPressureHourProfile $Day $signal $limit $pressure)
            if (!(Test-SHIRPressureHourProfile $queueHours $signalHours $matched $duration)) { return $false }
        }
        if ($duration -ge $threshold) { $state = 'SustainedPressure' }
    }
    return $state.Equals($capacity.State)
}

function Get-SHIRSupportedFinding($Day) {
    # Rebuild guest warnings for daily reports from the selected floors and
    # counters. Standalone findings may have no supporting guest fields.
    $daily = $Day.Schema -eq 2 -and $Day.ComparisonProfile -and $Day.Requested
    foreach ($finding in $Day.Findings) {
        if ($daily -and $finding.RuleId -in 'VM001','VM002') { continue }
        if ($daily -and $finding.RuleId -eq 'SHIR006' -and
            (Get-SHIRVersionSummary $Day.Nodes).Consistent -ne $false) { continue }
        if ($finding.RuleId -eq 'SHIR005' -and ($Day.Capacity.State -ne 'SustainedPressure' -or
            !(Test-SHIRPressureEvidence $Day))) { continue }
        $finding
    }
    if ($daily -and $Day.Requested.Guest) {
        Get-SHIRFinding $Day | Where-Object { $_.RuleId -in 'VM001','VM002' }
    }
}

function Get-SHIRBriefEvidence($Day) {
    # The operating review can include warnings. Never infer recovery from an outage,
    # missing observation or a report that would fail evidence validation.
    if ($Day.Hours -ne 24 -or !$Day.Complete -or $Day.Assessment.Cautions -or $Day.Assessment.Critical -or
        $Day.Assessment.Health -cnotmatch '\A(?:Healthy|Warning)\z' -or $Day.Findings -isnot [array] -or
        $Day.Assessment.Summary.Count -ne 5 -or !(Test-SHIRDailyEvidence $Day)) { return }

    $limits = Get-SHIRGateLimit $Day
    $rules = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($finding in $Day.Findings) {
        if ($finding.RuleId -isnot [string] -or $finding.RuleId -cnotmatch '\A(?:SHIR00[1-6]|VM00[12]|ADF00[12]|DATA001|OPS001)\z') { return }
        $null = $rules.Add($finding.RuleId)
    }
    # Do not copy historical messages into the brief or take a stored classification on trust.
    $observed = @(Get-SHIRFinding $Day | ForEach-Object RuleId)
    if (!$rules.SetEquals([string[]]$observed)) { return }
    if ($Day.Requested.Capacity -and $Day.Capacity.State -eq 'Unknown') { return }
    if ($Day.Requested.Guest) {
        $guest = Get-SHIRGuestThresholdResult $Day $limits.MemoryMB $limits.DiskMB $limits.GuestVolumes
        $memory = @($guest.Violations | Where-Object Signal -EQ Memory).Count
        if ($rules.Contains('VM001') -ne ($memory -gt 0) -or $rules.Contains('VM002') -ne ($guest.Violations.Count -gt $memory)) { return }
    }
    $finished = 0
    if ($Day.Requested.Pipeline) {
        $p = $Day.Pipeline
        if ($null -eq $p.FactorySucceeded) { return }
        $finished = $p.FactorySucceeded + $p.FactoryFailures
        if ($finished -and $null -eq (Get-SHIRDailySuccess $p)) { return }
    }
    $summary = @{}
    foreach ($row in $Day.Assessment.Summary) { $summary[$row.Name] = $row.Max }
    @{
        Rules = $rules
        RuntimeCPU = $summary.CpuPercentage
        Queue = $summary.QueueLength
        VMCPU = $Day.VM.PeakCPU
        Online = (Get-SHIRNodeInventory $Day).Exact
        Failures = $Day.Pipeline.FactoryFailures
        Finished = $finished
    }
}

function Get-SHIRBriefChange($Today, $Previous) {
    # Report absolute differences, including changes to or from zero.
    $metrics = @(
        ,@('RuntimeCPU', 'Runtime peak CPU', 5, ' pp')
        ,@('VMCPU', 'VM peak CPU', 5, ' pp')
        ,@('Queue', 'Peak queue', 1, '')
        ,@('Online', 'Online nodes', 1, '')
        ,@('Failures', 'Factory failures', 1, '')
    )
    foreach ($metric in $metrics) {
        $key, $name, $minimum, $unit = $metric
        if ($null -eq $Today[$key] -or $null -eq $Previous[$key]) { continue }
        $delta = [double]$Today[$key] - [double]$Previous[$key]
        if ([math]::Abs($delta) -ge $minimum) {
            $number = $delta.ToString('+0.##;-0.##;0', [cultureinfo]::InvariantCulture)
            "$name $number$unit"
        }
    }
}

function Get-SHIRBrief($Report, $History) {
    $gaps = @(Get-SHIRReportGap $Report)
    $confidence = if (!$Report.Complete -or $gaps) { 'Incomplete' }
    elseif ($Report.Assessment.Cautions -or $Report.Assessment.Summary.Verified -contains $false) { 'Caution' }
    else { 'Complete' }
    $brief = [pscustomobject]@{
        Confidence = $confidence
        Comparison = 'Unavailable'
        New = @()
        Recurring = @()
        Resolved = @()
        Changes = @()
        Priorities = @(Get-SHIRReviewItem $Report $gaps | Select-Object -First 3)
    }
    if (!$History -or $confidence -ne 'Complete' -or $Report.Hours -ne 24) { return $brief }

    # History is already filtered by Add-SHIRHistoryEvidence. Require an unambiguous
    # adjacent window and a matching profile, including the mapped VM and node limits.
    try {
        $ErrorActionPreference = 'Stop'
        $start = ConvertTo-SHIRUtcDate $Report.StartUtc
        if ($null -eq $start) { return $brief }
        $prior = @($History | Where-Object { (ConvertTo-SHIRUtcDate $_.EndUtc) -eq $start })
        if ($prior.Count -ne 1) { return $brief }
        $old = $prior[0]
        foreach ($key in 'Target', 'Runtime', 'ComparisonProfile') {
            if ($Report.$key -isnot [string] -or !$Report.$key -or $old.$key -isnot [string] -or
                !$Report.$key.Equals($old.$key, [StringComparison]::OrdinalIgnoreCase)) { return $brief }
        }
        foreach ($key in 'Pipeline', 'VM', 'Guest', 'Capacity', 'NodeWorkload') {
            if ([bool]$Report.Requested.$key -ne [bool]$old.Requested.$key) { return $brief }
        }
        $today = Get-SHIRBriefEvidence $Report
        $yesterday = Get-SHIRBriefEvidence $old
        if (!$today -or !$yesterday) { return $brief }

        # Only compare rules with evidence on both days. Multi-day trends, incomplete
        # telemetry and critical incidents need a separate review.
        $rules = @()
        if ($today.Online -and $yesterday.Online) { $rules += 'SHIR004' }
        if (!(@($Report.Nodes) + @($old.Nodes) | Where-Object { !(Test-SHIRWorkerVersion $_.Version) })) {
            $rules += 'SHIR006'
        }
        if ($Report.Requested.Capacity) {
            if ($Report.Capacity.SustainedMinutes -ne $old.Capacity.SustainedMinutes) { return $brief }
            $rules += 'SHIR005'
        }
        if ($today.Finished -and $yesterday.Finished) { $rules += 'ADF001' }
        if ($Report.Requested.Guest) { $rules += 'VM001', 'VM002' }
        $changes = @(Get-SHIRBriefChange $today $yesterday)
        foreach ($id in $rules) {
            if ($today.Rules.Contains($id)) {
                if ($yesterday.Rules.Contains($id)) { $brief.Recurring += $id }
                else { $brief.New += $id }
            }
            elseif ($yesterday.Rules.Contains($id)) { $brief.Resolved += $id }
        }
        $brief.Changes = $changes
        $brief.Comparison = 'Comparable'
    }
    catch {
        # Unusable history must not prevent today's priorities from being reported.
        return $brief
    }
    return $brief
}

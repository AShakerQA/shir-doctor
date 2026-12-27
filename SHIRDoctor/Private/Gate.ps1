function Get-SHIRGateField($Object, [string[]]$Names) {
    $keys = if ($Object -is [Collections.IDictionary]) { $Object.psbase.Keys } else { $Object.PSObject.Properties.Name }
    $fields = @{}
    foreach ($key in $keys) {
        # Preserve absent keys. The schema distinguishes missing sources from explicit nulls.
        if ($Names -notcontains $key) { continue }
        if ([array]::IndexOf($Names, $key) -lt 0) { throw 'Ambiguous gate field.' }
        $fields[$key] = $Object.$key
    }
    return $fields
}

function Test-SHIRPipelineWindow($Report) {
    # Older summaries can omit both bounds. If supplied, they must describe
    # the same instants as the enclosing report, even after a JSON round trip.
    $pipeline = $Report.Pipeline
    $keys = if ($pipeline -is [Collections.IDictionary]) { $pipeline.psbase.Keys } else { $pipeline.PSObject.Properties.Name }
    if ($keys -notcontains 'WindowStart' -and $keys -notcontains 'WindowEnd') { return $true }
    $start = ConvertTo-SHIRUtcDate $pipeline.WindowStart
    $end = ConvertTo-SHIRUtcDate $pipeline.WindowEnd
    if (!$start -or !$end -or $end -le $start) { return $false }
    if ($null -ne $Report.StartUtc -and (ConvertTo-SHIRUtcDate $Report.StartUtc) -ne $start) { return $false }
    if ($null -ne $Report.EndUtc -and (ConvertTo-SHIRUtcDate $Report.EndUtc) -ne $end) { return $false }
    return $null -eq $Report.Hours -or ($end - $start).TotalHours -eq $Report.Hours
}

function Test-SHIRRequestedPolicy($Data) {
    $request = Get-SHIRGateField $Data.Requested @('Policy')
    if (!$request.Policy) {
        # Older schema 2 reports carry only the result rows.
        return !$Data.ContainsKey('PolicyThresholds') -and !($request.ContainsKey('Policy') -and $Data.PolicyResults)
    }
    $saved = $Data.PolicyThresholds
    if (!$saved -or !$Data.PolicyResults) { return $false }
    [string[]]$rules = if ($saved -is [Collections.IDictionary]) { $saved.psbase.Keys } else { $saved.PSObject.Properties.Name }
    if ($rules.Count -ne $Data.PolicyResults.Count) { return $false }
    # Test-SHIRPolicyEvidence checks result uniqueness and recalculates each observation.
    foreach ($result in $Data.PolicyResults) {
        $rule = $result.Rule
        if ($rule -isnot [string] -or [array]::IndexOf($rules, $rule) -lt 0) { return $false }
        $limit = $saved.$rule
        if (($limit -isnot [int] -and $limit -isnot [long]) -or $limit -ne $result.Limit) { return $false }
    }
    return $true
}

function Test-SHIRGateContract($Report) {
    try {
        # Validate only gate fields. Reports can contain thousands of detailed run and copy records.
        $data = Get-SHIRGateField $Report @(
            'Schema', 'ModuleVersion', 'Target', 'Runtime', 'StartUtc', 'EndUtc', 'Hours', 'Requested',
            'Nodes', 'VM', 'Assessment', 'Pipeline', 'Guest', 'Gaps', 'Complete', 'PolicyResults',
            'Capacity', 'Trends', 'NodeWorkload', 'PolicyThresholds'
        )
        if ($null -ne $data.Pipeline) {
            $counts = 'FactoryRuns', 'FactoryFailures', 'RunsSelected', 'RunsInspected', 'RunsNotSelected', 'RunsFailedToInspect'
            $outcomes = 'FactorySucceeded', 'FactoryCancelled', 'FactoryInProgress'
            $data.Pipeline = Get-SHIRGateField $data.Pipeline ($counts + $outcomes + 'WindowBasis' + 'WindowStart' + 'WindowEnd' + 'Incomplete' + 'Copies')
            if (!(Test-SHIRPipelineWindow $data)) { return $false }
            if ($data.Pipeline.Copies -isnot [array] -or $data.Pipeline.Incomplete -isnot [bool]) { return $false }
            if ($data.Pipeline.Copies.Count -gt 20000) { return $false }
            if (!(Test-SHIRFactoryEvidence $Report.Pipeline -CheckCopies -RequireCounts -ReportEnd $Report.EndUtc)) { return $false }
            if (!$data.Pipeline.Incomplete -and $data.Gaps -contains 'Pipeline detail incomplete') { return $false }
            # The validator examined each original copy. Avoid serialising all rows again for Test-Json.
            $data.Pipeline.Copies = @()
        }
        $json = ConvertTo-Json -InputObject $data -Depth 12 -Compress -WarningAction Stop -ErrorAction Stop
        if (!(Test-Json -Json $json -SchemaFile "$PSScriptRoot/../daily.schema.json" -ErrorAction Stop)) { return $false }
        if (!(Test-SHIRRequestedPolicy $data)) { return $false }
        if ($data.Requested.Capacity -and !$data.Capacity) { return $false }
        if ($data.Requested.History -and ($data.Hours -ne 24 -or $data.Trends -isnot [array])) { return $false }
        if (!$data.Target.Trim() -or !$data.Runtime.Trim()) { return $false }
        $start = ConvertTo-SHIRUtcDate $data.StartUtc
        $end = ConvertTo-SHIRUtcDate $data.EndUtc
        return $null -ne $start -and $null -ne $end -and ($end - $start).TotalHours -eq $data.Hours
    }
    catch { return $false }
}

function Test-SHIRMeanRange([double]$Mean, [double]$Minimum, [double]$Maximum) {
    # Summing many repeated floating-point observations can move a mean
    # slightly beyond an endpoint. Scale each allowance to its own bound.
    return $Mean -ge $Minimum * (1.0 - 1e-10) -and $Mean -le $Maximum * (1.0 + 1e-10)
}

function Test-SHIRMetricRange($Row, $Maximum) {
    if (!(Test-SHIRMeasurement $Row.Samples -Whole) -or $Row.Samples -gt $Maximum) { return $false }
    if (!$Row.Samples) { return $null -eq $Row.Min -and $null -eq $Row.Mean -and $null -eq $Row.Max }
    foreach ($field in 'Min', 'Mean', 'Max') {
        if (!(Test-SHIRMeasurement $Row.$field)) { return $false }
    }
    if ($Row.Min -gt $Row.Max) { return $false }
    if ($Row.Name -eq 'AvailableMemory' -and $Row.Min -le 0) { return $false }
    if ($Row.Name -eq 'CpuPercentage' -and $Row.Max -gt 100) { return $false }
    # Both extrema are observed. The other readings can all be at either end.
    if ($Row.Samples -eq 1 -and $Row.Min -ne $Row.Max) { return $false }
    $other = [double]$Row.Samples - 1
    $low = ($other * $Row.Min + $Row.Max) / $Row.Samples
    $high = ($other * $Row.Max + $Row.Min) / $Row.Samples
    return Test-SHIRMeanRange $Row.Mean $low $high
}

function Test-SHIRVMMeasurement($Samples, $Value, $Maximum) {
    if (!(Test-SHIRMeasurement $Samples -Whole) -or $Samples -gt $Maximum) { return $false }
    if (!$Samples) { return $null -eq $Value }
    return Test-SHIRMeasurement $Value
}

function Test-SHIRRunningPower($Power) {
    return $Power -is [string] -and 'PowerState/running'.Equals($Power, [StringComparison]::OrdinalIgnoreCase)
}

function Test-SHIRVMCPUProfile($VM) {
    # Older reports may carry only a peak. Even without a percentile, one
    # observation must equal the peak and every other reading is nonnegative.
    if ($null -eq $VM.P95CPU -and $null -eq $VM.AverageCPU) { return $true }
    $n = $VM.CPUSamples
    if (!(Test-SHIRMeasurement $n -Whole) -or !$n -or !(Test-SHIRMeasurement $VM.PeakCPU)) { return $false }
    $peak = [double]$VM.PeakCPU
    $low = $peak / $n
    $high = $peak
    if ($null -ne $VM.P95CPU) {
        $p95 = $VM.P95CPU
        if (!(Test-SHIRMeasurement $p95) -or $p95 -gt $peak) { return $false }
        # Get-SHIRPercentile95 uses nearest rank. At least rank readings
        # are <= P95, and the readings from rank through n are >= P95.
        $rank = [math]::Ceiling(0.95 * $n)
        $tail = [double]$n - $rank
        if (!$tail -and $p95 -ne $peak) { return $false }
        $low = ($peak + $tail * $p95) / $n
        $high = ($rank * $p95 + $tail * $peak) / $n
    }
    return $null -eq $VM.AverageCPU -or ((Test-SHIRMeasurement $VM.AverageCPU) -and
        (Test-SHIRMeanRange $VM.AverageCPU $low $high))
}

function Test-SHIRSharedVM($Report, $Mapped) {
    $primary = $Report.VM
    if (![string]::Equals($Mapped.Power, $primary.Power, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    # Starting in 2.35, both sections use the same read, including failed reads.
    if ([version]$Report.ModuleVersion -lt [version]'2.35') { return $true }
    foreach ($field in 'CPUSamples', 'PeakCPU', 'P95CPU', 'AverageCPU') {
        if ($Mapped.$field -ne $primary.$field) { return $false }
    }
    foreach ($counter in 'Disk Read Bytes', 'Disk Write Bytes', 'Network In Total', 'Network Out Total') {
        if ($Mapped.IO.$counter.Samples -ne $primary.IO.$counter.Samples -or
            $Mapped.IO.$counter.Bytes -ne $primary.IO.$counter.Bytes) { return $false }
    }
    return $true
}

function Test-SHIRWorkloadEvidence($Report, $Registered, $Minimum) {
    $rows = $Report.NodeWorkload
    if (!$Report.Requested.NodeWorkload) { return $null -eq $rows }
    if ($rows -isnot [array] -or $rows.Count -ne $Registered.psbase.Count) { return $false }
    $gap = $Report.Gaps -ccontains 'Node workload'
    if (!$rows -and !$gap) { return $false }
    foreach ($row in $rows) {
        if ($row.Node -isnot [string] -or !$Registered.ContainsKey($row.Node)) { return $false }
        $node = $Registered[$row.Node]
        $Registered.Remove($row.Node)
        if (![object]::Equals($row.Status, $node.Status) -or ![object]::Equals($row.Jobs, $node.Jobs) -or
            ![object]::Equals($row.Limit, $node.Limit)) { return $false }
        if ($row.Verified -isnot [bool] -or (!$row.Verified -and !$gap)) { return $false }
        if ($row.Metrics -isnot [array] -or $row.Metrics.Count -ne 2) { return $false }
        $expected = @('CpuPercentage','AvailableMemory')
        $verified = $true
        foreach ($metric in $row.Metrics) {
            if ($metric.Name -isnot [string] -or $metric.Name -cnotin $expected -or $metric.Verified -isnot [bool]) { return $false }
            $expected = @($expected | Where-Object { $_ -cne $metric.Name })
            if (!$metric.Verified) { $verified = $false }
            if ($metric.Code) {
                if ($metric.Verified -or $null -ne $metric.Samples) { return $false }
                continue
            }
            if (!(Test-SHIRMetricRange $metric ($Report.Hours * 60))) { return $false }
            $flat = $metric.Name -eq 'CpuPercentage' -and $metric.Samples -ge 60 -and $metric.Min -eq $metric.Max
            if ($metric.Verified -and ($flat -or $metric.Samples -lt $Minimum)) { return $false }
        }
        if ($row.Verified -ne $verified) { return $false }
        if ($row.VMName) {
            Assert-SHIRResourceName VM $row.VMName
            $mappedGap = $Report.Gaps -ccontains 'Mapped node VM'
            if (!(Test-SHIRMappedVM $row.VM $Minimum ($Report.Hours * 60) -AllowIncomplete:$mappedGap)) { return $false }
            if (!(Test-SHIRVMCPUProfile $row.VM)) { return $false }
            if ($row.VMName -eq $Report.VMName -and !(Test-SHIRSharedVM $Report $row.VM)) { return $false }
        }
        elseif ($null -ne $row.VM) { return $false }
    }
    return $true
}

function Test-SHIRAvailabilityEvidence($Report, $Samples) {
    # Older schema 2 reports can omit availability. A gate-eligible summary has no zero or mixed minutes.
    $fields = Get-SHIRGateField $Report @('Availability')
    if (!$fields.ContainsKey('Availability')) { return $true }
    $availability = $fields.Availability
    foreach ($key in 'OnlineMinutes', 'ZeroMinutes', 'MixedMinutes', 'UnobservedMinutes') {
        if (!(Test-SHIRMeasurement $availability.$key -Whole)) { return $false }
    }
    if ($availability.ZeroMinutes -or $availability.MixedMinutes -or $availability.OnlineMinutes -ne $Samples -or
        $availability.UnobservedMinutes -ne ($Report.Hours * 60 - $Samples)) { return $false }
    if ($availability.Periods -isnot [array] -or $availability.Periods.Count -or
        $availability.Interruptions -or $availability.LongestZeroMinutes) { return $false }
    if ($null -ne $availability.ObservedPercent) {
        if (!$Samples -or !(Test-SHIRMeasurement $availability.ObservedPercent) -or $availability.ObservedPercent -ne 100) { return $false }
    }
    return $true
}

function Test-SHIRRuntimeEvidence($Report, $Minimum, $Limits) {
    $signals = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $missing = $Report.Assessment.Missing
    foreach ($row in $Report.Assessment.Summary) {
        if ($row.Name -isnot [string] -or !$signals.Add($row.Name) -or $row.Verified -isnot [bool] -or
            $row.Definition -isnot [string] -or $row.Definition -cnotmatch '\Aminute-v1\z' -or
            !(Test-SHIRMeasurement $row.Invalid -Whole) -or !(Test-SHIRMetricRange $row ($Report.Hours * 60))) { return $false }
        # A measured outage is a valid historical reading but cannot pass the gate.
        if ($row.Name -eq 'AvailableNodeNumber' -and (($row.Samples -and $row.Min -lt 1) -or
            !(Test-SHIRAvailabilityEvidence $Report $row.Samples))) { return $false }
        # A partial report must declare the missing signal itself. Strict mode checks this same list.
        if ($row.Samples -lt $Minimum -and $missing -cnotcontains $row.Name) { return $false }
        if ($row.Invalid -and $missing -cnotcontains "$($row.Name) validity") { return $false }
        $flat = $row.Name -eq 'CpuPercentage' -and $row.Samples -ge 60 -and $row.Min -eq $row.Max
        if ($flat -and !$Report.Assessment.Cautions) { return $false }
        if ($row.Verified -ne (!$flat -and !$row.Invalid -and $row.Samples -ge $Minimum)) { return $false }
        if ($Report.Assessment.Health -eq 'Healthy' -and $Limits.ContainsKey($row.Name) -and $row.Max -ge $Limits[$row.Name]) { return $false }
    }
    foreach ($name in 'CpuPercentage', 'AvailableMemory', 'AvailableNodeNumber', 'QueueLength', 'AverageTaskPickupDelay') {
        if (!$signals.Contains($name)) { return $false }
    }
    if (!$Report.Nodes.Count -and $missing -cnotcontains 'Nodes') { return $false }
    $registered = Get-SHIRNodeIndex $Report.Nodes
    if (!(Test-SHIRWorkloadEvidence $Report $registered $Minimum)) { return $false }
    foreach ($node in $Report.Nodes) {
        if ($null -ne $node.Status -and ($node.Status -isnot [string] -or
            [string]::Equals($node.Status, 'Offline', [StringComparison]::OrdinalIgnoreCase))) { return $false }
        if ($null -ne $node.Jobs -and !(Test-SHIRMeasurement $node.Jobs -Whole)) { return $false }
        if ($null -ne $node.Limit -and !(Test-SHIRMeasurement $node.Limit -Whole)) { return $false }
        if ((!$node.Status -or !$node.Status.Trim()) -and $missing -cnotcontains 'Node status') { return $false }
        if ((!$node.Limit -or $null -eq $node.Jobs) -and $missing -cnotcontains 'Job snapshot') { return $false }
        if ($node.Status -and !(Test-SHIROnlineStatus $node.Status) -and $Report.Assessment.Health -eq 'Healthy') { return $false }
    }
    return $true
}

function Test-SHIRHostEvidence($Report, $Minimum, $Limits) {
    $vm = $Report.VM
    $missing = $Report.Assessment.Missing
    foreach ($issue in @($Report.CollectionErrors) + @($vm.CollectionErrors)) {
        # Available Memory Bytes is optional even when the other VM metrics were requested.
        if ($null -ne $issue -and $issue.Metric -ne 'Available Memory Bytes' -and $missing -cnotcontains $issue.Metric) { return $false }
    }
    if ($null -ne $vm) {
        if ($null -ne $vm.Power -and !(Test-SHIRRunningPower $vm.Power)) { return $false }
        if (!$vm.Power) {
            # A VM can return metrics without a power status or an Azure error.
            if ($missing -cnotcontains 'VM') { return $false }
            if (!$vm.CollectionErrors -and $null -eq $vm.CPUSamples) { return $false }
        }
        $maximum = $Report.Hours * 60
        if ($null -eq $vm.CPUSamples) {
            if ($null -ne $vm.PeakCPU) { return $false }
        }
        elseif (!(Test-SHIRVMMeasurement $vm.CPUSamples $vm.PeakCPU $maximum) -or $vm.PeakCPU -gt 100) { return $false }
        if (!(Test-SHIRVMCPUProfile $vm)) { return $false }
        if ($Report.Assessment.Health -eq 'Healthy' -and $vm.PeakCPU -ge $Limits.VM) { return $false }
        if ($vm.CPUSamples -lt $Minimum -and $missing -cnotcontains 'VM CPU') { return $false }
        foreach ($counter in 'Disk Read Bytes', 'Disk Write Bytes', 'Network In Total', 'Network Out Total') {
            $io = $vm.IO.$counter
            if ($null -eq $io -and $missing -ccontains $counter) { continue }
            if (!(Test-SHIRVMMeasurement $io.Samples $io.Bytes $maximum)) { return $false }
            if ($io.Samples -lt $Minimum -and $missing -cnotcontains $counter) { return $false }
        }
    }
    if ($Report.Requested.Guest -and !(Test-SHIRGuestEvidence $Report $Minimum)) { return $false }
    if ($Limits.MemoryMB -or $Limits.DiskMB) {
        if (!$Report.Requested.Guest) { return $false }
        $result = Get-SHIRGuestThresholdResult $Report.Guest.Counters $Limits.MemoryMB $Limits.DiskMB $Limits.GuestVolumes
        foreach ($gap in $result.Gaps) { if ($Report.Gaps -cnotcontains $gap) { return $false } }
        if ($Report.Assessment.Health -eq 'Healthy' -and $result.Breaches) { return $false }
    }
    return $true
}

function Test-SHIRGuestEvidence($Report, $Minimum) {
    if (!$Report.Requested.VM) { return $false }
    $guest = $Report.Guest
    if ($null -eq $guest) { return [bool]($Report.Gaps -clike 'Guest query failed (*)') }
    $rows = $guest.Counters
    if ($rows -isnot [array] -or $rows.Count -gt 2048) { return $false }
    $errors = $guest.QueryErrors
    if ($errors -is [Collections.IDictionary]) { $failed = @($errors.psbase.Keys) }
    elseif ($errors -is [pscustomobject]) { $failed = @($errors.PSObject.Properties | ForEach-Object Name) }
    else { return $false }
    if ($failed -cnotmatch '\A(?:Perf|InsightsMetrics)\z') { return $false }
    if ($failed.Count -and $Report.Gaps -cnotcontains 'Guest query incomplete') { return $false }
    foreach ($signal in 'Memory','Disk') {
        if ($rows.Signal -notcontains $signal -and $Report.Gaps -cnotcontains "Guest $signal") { return $false }
    }

    # Recompute the collector's distinct-minute coverage, even when a different source has a gap.
    $counts = @{Perf = 0; InsightsMetrics = 0}
    try {
        $start = ConvertTo-SHIRUtcDate $Report.StartUtc
        $end = ConvertTo-SHIRUtcDate $Report.EndUtc
        if ((ConvertTo-SHIRUtcDate $guest.StartUtc) -ne $start -or (ConvertTo-SHIRUtcDate $guest.EndUtc) -ne $end) { return $false }
        foreach ($row in $rows) {
            if ($row.Source -isnot [string] -or $row.Source -cnotmatch '\A(?:Perf|InsightsMetrics)\z' -or
                $row.Signal -isnot [string] -or $row.Signal -cnotmatch '\A(?:Memory|Disk)\z' -or
                $row.Sufficient -isnot [bool] -or !(Test-SHIRMeasurement $row.MinimumMB) -or
                !(Test-SHIRMeasurement $row.Samples -Whole) -or $row.Samples -lt 1 -or $row.Samples -gt 60 * $Report.Hours) { return $false }
            if ($null -ne $row.Volume -and ($row.Volume -isnot [string] -or $row.Volume -match '\p{Cc}')) { return $false }
            if ($row.Signal -eq 'Disk' -and [string]::IsNullOrWhiteSpace($row.Volume)) { return $false }
            $counts[$row.Source]++
            $latest = $null
            if ($null -ne $row.Latest) {
                $latest = ConvertTo-SHIRUtcDate $row.Latest
                if ($null -eq $latest -or $latest -lt $start -or $latest -ge $end) { return $false }
            }
            $sufficient = $row.Samples -ge $Minimum -and $latest -ge $start.AddMinutes($row.Samples - 1)
            if ($row.Sufficient -ne $sufficient -or (!$sufficient -and $Report.Gaps -cnotcontains "Guest $($row.Signal)")) { return $false }
        }
    }
    catch { return $false }
    foreach ($source in $counts.Keys) {
        if ($counts[$source] -gt 1024 -or ($counts[$source] -and $failed -contains $source)) { return $false }
        $expected = if ($counts[$source]) { 'Available' } elseif ($failed -contains $source) { 'QueryFailed' } else { 'NoData' }
        if ($guest.Sources.$source -isnot [string] -or !$expected.Equals($guest.Sources.$source)) { return $false }
    }
    return $true
}

function Get-SHIRGateLimit($Report) {
    # Older reports without a comparison profile can only be checked against the
    # maximum allowed thresholds. A disk policy needs the actual volume selection.
    $limits = @{CpuPercentage = 100; VM = 100; QueueLength = 100000}
    if ($null -eq $Report.ComparisonProfile) { return $limits }
    if ($Report.ComparisonProfile -isnot [string]) { throw 'Invalid comparison profile.' }
    $settings = ConvertFrom-Json -InputObject $Report.ComparisonProfile -Depth 4 -NoEnumerate -ErrorAction Stop
    if ($settings -isnot [array] -or $settings.Count -lt 8 -or $settings[7] -isnot [string]) { throw 'Invalid comparison profile.' }
    if ($Report.Requested.VM) {
        Assert-SHIRResourceName Group $Report.VMResourceGroup
        Assert-SHIRResourceName VM $Report.VMName
        if ($settings[5] -isnot [string] -or !$Report.VMResourceGroup.Equals($settings[5], [StringComparison]::OrdinalIgnoreCase) -or
            $settings[6] -isnot [string] -or !$Report.VMName.Equals($settings[6], [StringComparison]::OrdinalIgnoreCase)) {
            throw 'VM identity differs from the comparison profile.'
        }
    }
    # Preserve Invoke-SHIRDailyReport's positional profile format for historical comparisons.
    $index = 0
    foreach ($name in 'CpuPercentage', 'VM', 'QueueLength') {
        $value = $settings[$index++]
        if (!(Test-SHIRMeasurement $value -Whole) -or $value -lt 1 -or $value -gt $limits[$name]) {
            throw 'Invalid comparison threshold.'
        }
        $limits[$name] = $value
    }
    foreach ($name in 'MemoryMB', 'DiskMB') {
        $value = $settings[$index++]
        if (!(Test-SHIRMeasurement $value -Whole) -or $value -gt [int]::MaxValue) { throw 'Invalid guest threshold.' }
        $limits[$name] = $value
    }
    if ($settings[7]) { $limits.GuestVolumes = $settings[7] -split ',' }
    if ($limits.DiskMB -and (!$limits.GuestVolumes -or ($limits.GuestVolumes -cnotmatch '\A[A-Za-z]:\z'))) {
        throw 'Invalid guest disk selection.'
    }
    return $limits
}

function Test-SHIRPolicyEvidence($Report, $Limits) {
    if (!$Report.PolicyResults) { return $true }
    $thresholds = @{}
    $claims = @{}
    foreach ($policy in $Report.PolicyResults) {
        if ($policy.Rule -isnot [string] -or $thresholds.ContainsKey($policy.Rule)) { return $false }
        if ($null -ne $policy.Observed -and !(Test-SHIRMeasurement $policy.Observed)) { return $false }
        $thresholds[$policy.Rule] = $policy.Limit
        $claims[$policy.Rule] = $policy
    }
    if ($thresholds.ContainsKey('maximumQueueSeconds')) {
        foreach ($copy in $Report.Pipeline.Copies) {
            if ($null -ne $copy.QueueSeconds -and !(Test-SHIRMeasurement $copy.QueueSeconds)) { return $false }
        }
    }
    if ($thresholds.ContainsKey('maximumFailurePercent') -and $Report.Pipeline -and $null -eq $Report.Pipeline.FactorySucceeded) {
        return $false
    }
    # Reuse the offline evaluator so a self-consistent claim still has to match its source.
    $results = @(Test-SHIRPolicy $Report @{thresholds = $thresholds} -GuestVolumes $Limits.GuestVolumes)
    if ($results.Count -ne $claims.Count) { return $false }
    foreach ($result in $results) {
        if ($result.State -eq 'Unknown' -and $Report.Gaps -cnotcontains 'Policy evidence') { return $false }
        $claim = $claims[$result.Rule]
        if (!$result.State.Equals($claim.State) -or $result.Observed -ne $claim.Observed) { return $false }
    }
    return $true
}

function Test-SHIRDailyEvidence($Report) {
    if ($Report.Complete -isnot [bool] -or $Report.Gaps -isnot [array]) { return $false }
    if ($Report.Assessment.Summary -isnot [array] -or $Report.Nodes -isnot [array]) { return $false }
    if (!(Test-SHIRGateContract $Report)) { return $false }
    foreach ($field in 'Critical', 'Warnings', 'Missing', 'Cautions') {
        $items = $Report.Assessment.$field
        if ($items -isnot [array]) { return $false }
        foreach ($item in $items) {
            if ($item -isnot [string] -or !$item.Trim()) { return $false }
        }
    }
    foreach ($gap in $Report.Gaps) {
        if ($gap -isnot [string] -or !$gap.Trim()) { return $false }
    }
    foreach ($signal in $Report.Assessment.Missing) {
        if ($Report.Gaps -cnotcontains $signal) { return $false }
    }
    if ($Report.Assessment.Health -eq 'Healthy' -and $Report.Assessment.Missing.Count) { return $false }
    if ($Report.Requested.VM -ne ($null -ne $Report.VM)) { return $false }
    if (!$Report.Requested.Guest -and $null -ne $Report.Guest) { return $false }
    if ($Report.Requested.Pipeline) {
        if ($Report.Gaps -contains 'Pipeline query failed (ConflictingRun)') { return $false }
        if ($null -eq $Report.Pipeline -and !($Report.Gaps -clike 'Pipeline query failed (*)')) { return $false }
        if ($Report.Pipeline.Incomplete -and $Report.Gaps -cnotcontains 'Pipeline detail incomplete') { return $false }
    }
    elseif ($null -ne $Report.Pipeline) { return $false }
    try {
        $ErrorActionPreference = 'Stop'
        $minimum = Get-SHIRMinimumSampleCount $Report.Hours
        $limits = Get-SHIRGateLimit $Report
        if (!(Test-SHIRRuntimeEvidence $Report $minimum $limits)) { return $false }
        if (!(Test-SHIRHostEvidence $Report $minimum $limits)) { return $false }
        return Test-SHIRPolicyEvidence $Report $limits
    }
    catch { return $false }
}

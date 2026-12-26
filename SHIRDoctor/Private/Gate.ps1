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

function Test-SHIRGateContract($Report) {
    try {
        # Validate only gate fields. Reports can contain thousands of detailed run and copy records.
        $data = Get-SHIRGateField $Report @(
            'Schema', 'ModuleVersion', 'Target', 'Runtime', 'StartUtc', 'EndUtc', 'Hours', 'Requested',
            'Nodes', 'VM', 'Assessment', 'Pipeline', 'Guest', 'Gaps', 'Complete', 'PolicyResults',
            'Capacity', 'Trends', 'NodeWorkload'
        )
        if ($null -ne $data.Pipeline) {
            $counts = 'FactoryRuns', 'FactoryFailures', 'RunsSelected', 'RunsInspected', 'RunsNotSelected', 'RunsFailedToInspect'
            $outcomes = 'FactorySucceeded', 'FactoryCancelled', 'FactoryInProgress'
            $data.Pipeline = Get-SHIRGateField $data.Pipeline ($counts + $outcomes + 'WindowBasis' + 'Incomplete' + 'Copies')
            if ($data.Pipeline.Copies -isnot [array] -or $data.Pipeline.Incomplete -isnot [bool]) { return $false }
            if ($data.Pipeline.Copies.Count -gt 20000 -or ($data.Pipeline.Copies.Count -and !$data.Pipeline.RunsInspected)) { return $false }
            $data.Pipeline.Copies = @()
            foreach ($count in $counts) {
                if (!(Test-SHIRMeasurement $data.Pipeline.$count -Whole)) { return $false }
            }
            $pipeline = $data.Pipeline
            $classified = $pipeline.FactoryFailures
            foreach ($outcome in $outcomes) {
                if (!$pipeline.ContainsKey($outcome)) { continue }
                if (!(Test-SHIRMeasurement $pipeline.$outcome -Whole)) { return $false }
                $classified += $pipeline.$outcome
            }
            if ($classified -gt $pipeline.FactoryRuns -or
                $pipeline.RunsSelected + $pipeline.RunsNotSelected -ne $pipeline.FactoryRuns -or
                $pipeline.RunsInspected + $pipeline.RunsFailedToInspect -ne $pipeline.RunsSelected) { return $false }
            if (!$pipeline.Incomplete -and ($pipeline.RunsNotSelected -or $pipeline.RunsFailedToInspect)) { return $false }
        }
        $json = ConvertTo-Json -InputObject $data -Depth 12 -Compress -WarningAction Stop -ErrorAction Stop
        if (!(Test-Json -Json $json -SchemaFile "$PSScriptRoot/../daily.schema.json" -ErrorAction Stop)) { return $false }
        if ($data.Requested.Capacity -and !$data.Capacity) { return $false }
        if ($data.Requested.History -and ($data.Hours -ne 24 -or $data.Trends -isnot [array])) { return $false }
        if ($data.Requested.NodeWorkload) {
            if ($data.NodeWorkload -isnot [array] -or $data.NodeWorkload.Count -ne $data.Nodes.Count) { return $false }
            foreach ($row in $data.NodeWorkload) {
                if ($row.Verified -isnot [bool] -or ($data.Complete -and !$row.Verified)) { return $false }
            }
        }
        if (!$data.Target.Trim() -or !$data.Runtime.Trim()) { return $false }
        $window = [datetimeoffset]$data.EndUtc - [datetimeoffset]$data.StartUtc
        return $window.TotalHours -eq $data.Hours
    }
    catch { return $false }
}

function Test-SHIRRuntimeEvidence($Report, $Minimum, $Limits) {
    $signals = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($row in $Report.Assessment.Summary) {
        if ($row.Name -isnot [string] -or !$signals.Add($row.Name) -or $row.Verified -isnot [bool] -or
            $row.Definition -isnot [string] -or $row.Definition -cnotmatch '\Aminute-v1\z' -or
            !(Test-SHIRMeasurement $row.Samples -Whole) -or !(Test-SHIRMeasurement $row.Invalid -Whole)) { return $false }
        if ($row.Samples -gt 60 * $Report.Hours) { return $false }
        if (!$row.Samples) {
            if ($Report.Complete -or $row.Verified -or $null -ne $row.Min -or $null -ne $row.Mean -or $null -ne $row.Max) { return $false }
            continue
        }
        foreach ($field in 'Min', 'Mean', 'Max') {
            if (!(Test-SHIRMeasurement $row.$field)) { return $false }
        }
        if ($row.Min -gt $row.Max -or ($row.Name -eq 'AvailableNodeNumber' -and $row.Min -lt 1)) { return $false }
        # Averaging repeated floating-point values can round slightly outside the observed range.
        $tolerance = [math]::Max(1.0, [double]$row.Max) * 1e-10
        if ($row.Mean -lt $row.Min - $tolerance -or $row.Mean -gt $row.Max + $tolerance) { return $false }
        if ($row.Name -eq 'AvailableMemory' -and $row.Min -le 0) { return $false }
        if ($row.Name -eq 'CpuPercentage' -and $row.Max -gt 100) { return $false }
        if ($Report.Assessment.Health -eq 'Healthy' -and $Limits.ContainsKey($row.Name) -and $row.Max -ge $Limits[$row.Name]) { return $false }
        if (($Report.Complete -or $row.Verified) -and ($row.Invalid -or $row.Samples -lt $Minimum)) { return $false }
        if ($row.Name -eq 'CpuPercentage' -and $row.Samples -ge 60 -and $row.Min -eq $row.Max) {
            if (!$Report.Assessment.Cautions -or $row.Verified) { return $false }
        }
        elseif ($Report.Complete -and !$row.Verified) { return $false }
    }
    foreach ($name in 'CpuPercentage', 'AvailableMemory', 'AvailableNodeNumber', 'QueueLength', 'AverageTaskPickupDelay') {
        if (!$signals.Contains($name)) { return $false }
    }
    if ($Report.Complete -and !$Report.Nodes.Count) { return $false }
    foreach ($node in $Report.Nodes) {
        if ($null -ne $node.Status -and ($node.Status -isnot [string] -or $node.Status -eq 'Offline')) { return $false }
        if ($null -ne $node.Jobs -and !(Test-SHIRMeasurement $node.Jobs -Whole)) { return $false }
        if ($null -ne $node.Limit -and !(Test-SHIRMeasurement $node.Limit -Whole)) { return $false }
        if ($Report.Complete -and (!$node.Status -or !$node.Status.Trim() -or !$node.Limit -or $null -eq $node.Jobs)) { return $false }
        if ($node.Status -and $node.Status -ne 'Online' -and $Report.Assessment.Health -eq 'Healthy') { return $false }
    }
    return $true
}

function Test-SHIRHostEvidence($Report, $Minimum, $Limits) {
    $vm = $Report.VM
    if ($Report.Complete) {
        foreach ($issue in @($Report.CollectionErrors) + @($vm.CollectionErrors)) {
            # Available Memory Bytes is optional even when the other VM metrics were requested.
            if ($null -ne $issue -and $issue.Metric -ne 'Available Memory Bytes') { return $false }
        }
    }
    if ($null -ne $vm) {
        if ($null -ne $vm.Power -and ($vm.Power -isnot [string] -or $vm.Power -ne 'PowerState/running')) { return $false }
        if (!$vm.Power) {
            # A VM can return metrics without a power status or an Azure error.
            if ($Report.Complete -or $Report.Gaps -notcontains 'VM') { return $false }
            if (!$vm.CollectionErrors -and $null -eq $vm.CPUSamples) { return $false }
        }
        if ($null -ne $vm.PeakCPU -and (!(Test-SHIRMeasurement $vm.PeakCPU) -or $vm.PeakCPU -gt 100)) { return $false }
        if ($Report.Assessment.Health -eq 'Healthy' -and $vm.PeakCPU -ge $Limits.VM) { return $false }
        $maximum = $Report.Hours * 60
        if ($null -ne $vm.CPUSamples -and (!(Test-SHIRMeasurement $vm.CPUSamples -Whole) -or $vm.CPUSamples -gt $maximum)) { return $false }
        if ([bool]$vm.CPUSamples -ne ($null -ne $vm.PeakCPU) -or ($Report.Complete -and $vm.CPUSamples -lt $Minimum)) { return $false }
        foreach ($counter in 'Disk Read Bytes', 'Disk Write Bytes', 'Network In Total', 'Network Out Total') {
            $io = $vm.IO.$counter
            if ($null -eq $io -and !$Report.Complete) { continue }
            if (!(Test-SHIRMeasurement $io.Samples -Whole) -or $io.Samples -gt $maximum) { return $false }
            if ([bool]$io.Samples -ne ($null -ne $io.Bytes) -or ($Report.Complete -and $io.Samples -lt $Minimum)) { return $false }
            if ($null -ne $io.Bytes -and !(Test-SHIRMeasurement $io.Bytes)) { return $false }
        }
    }
    if ($Report.Requested.Guest -and !(Test-SHIRGuestEvidence $Report $Minimum)) { return $false }
    if ($Limits.MemoryMB -or $Limits.DiskMB) {
        if (!$Report.Requested.Guest) { return $false }
        $result = Get-SHIRGuestThresholdResult $Report.Guest.Counters $Limits.MemoryMB $Limits.DiskMB $Limits.GuestVolumes
        if ($Report.Complete -and $result.Gaps) { return $false }
        if ($Report.Assessment.Health -eq 'Healthy' -and $result.Breaches) { return $false }
    }
    return $true
}

function Test-SHIRGuestEvidence($Report, $Minimum) {
    if (!$Report.Requested.VM) { return $false }
    $guest = $Report.Guest
    if ($null -eq $guest) { return !$Report.Complete }
    $rows = $guest.Counters
    if ($rows -isnot [array] -or $rows.Count -gt 2048) { return $false }
    $errors = $guest.QueryErrors
    if ($errors -is [Collections.IDictionary]) { $failed = @($errors.psbase.Keys) }
    elseif ($errors -is [pscustomobject]) { $failed = @($errors.PSObject.Properties | ForEach-Object Name) }
    else { return $false }
    if ($failed -cnotmatch '\A(?:Perf|InsightsMetrics)\z') { return $false }
    if ($Report.Complete -and ($failed.Count -or $rows.Signal -notcontains 'Memory' -or $rows.Signal -notcontains 'Disk')) {
        return $false
    }

    # Recompute the collector's distinct-minute coverage, even when a different source has a gap.
    $counts = @{Perf = 0; InsightsMetrics = 0}
    try {
        $start = [datetimeoffset]$Report.StartUtc
        $end = [datetimeoffset]$Report.EndUtc
        if ([datetimeoffset]$guest.StartUtc -ne $start -or [datetimeoffset]$guest.EndUtc -ne $end) { return $false }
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
                $latest = [datetimeoffset]$row.Latest
                if ($latest -lt $start -or $latest -ge $end) { return $false }
            }
            $sufficient = $row.Samples -ge $Minimum -and $latest -ge $start.AddMinutes($row.Samples - 1)
            if ($row.Sufficient -ne $sufficient -or ($Report.Complete -and !$sufficient)) { return $false }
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
    if ($Report.Complete -and ($Report.Assessment.Missing.Count -or $Report.Pipeline.Incomplete)) { return $false }
    foreach ($source in 'Pipeline', 'Guest', 'VM') {
        if ($Report.Requested.$source) {
            if ($Report.Complete -and $null -eq $Report.$source) { return $false }
        }
        elseif ($null -ne $Report.$source) { return $false }
    }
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

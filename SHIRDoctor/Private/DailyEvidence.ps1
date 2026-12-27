function Test-SHIROnlineStatus($Status) {
    # Linguistic equality can ignore invisible characters in a provider label.
    return $Status -is [string] -and 'Online'.Equals($Status, [StringComparison]::OrdinalIgnoreCase)
}

function Get-SHIRNodeIndex($Nodes, $Field = 'Name') {
    # Fail before emitting any rows. Node names are case-insensitive throughout the report.
    $index = @{}
    try {
        foreach ($node in $Nodes) {
            $name = $node.$Field
            Assert-SHIRResourceName Node $name
            if ($index.ContainsKey($name)) { throw 'Ambiguous node identity.' }
            $index[$name] = $node
        }
    }
    catch {
        # Distinguish contradictory provider records from an unavailable read in partial mode.
        $failure = [InvalidOperationException]::new('Expected valid, distinct node identities.')
        $failure.Data['SHIRCode'] = 'InvalidNodeIdentity'
        throw $failure
    }
    return $index
}

function Test-SHIRNodeIdentity($Nodes, [switch]$RequireNames) {
    # Standalone callers can supply anonymous rows. Once named, every worker must be distinct.
    if (!$RequireNames -and !($Nodes | Where-Object { $null -ne $_.Name })) { return $true }
    try { $null = Get-SHIRNodeIndex $Nodes }
    catch { return $false }
    return $true
}

function Get-SHIRNodeInventory($Report, [switch]$RequireNames) {
    # A successful empty read establishes zero. A missing or ambiguous inventory
    # cannot establish even an upper bound on the number of online workers.
    if ($null -eq $Report.Nodes -or $Report.CollectionErrors.Metric -contains 'Nodes') { return }
    # A legacy summary may declare an inventory gap without recording read errors.
    if (!$Report.Nodes -and $null -eq $Report.CollectionErrors -and $Report.Assessment.Missing -contains 'Nodes') { return }
    if (!(Test-SHIRNodeIdentity $Report.Nodes -RequireNames:($RequireNames -or $Report.Schema))) { return }
    $unknown = 0
    $online = @(foreach ($node in $Report.Nodes) {
        if (Test-SHIROnlineStatus $node.Status) { $node }
        elseif ($node.Status -isnot [string] -or !$node.Status.Trim()) { $unknown++ }
    })
    @{
        Minimum = $online.Count
        Maximum = $online.Count + $unknown
        Exact   = $(if (!$unknown) { $online.Count })
        Online  = $online
    }
}

function Test-SHIRJobSnapshot($Node) {
    (Test-SHIRMeasurement $Node.Jobs -Whole) -and (Test-SHIRMeasurement $Node.Limit -Whole) -and $Node.Limit -gt 0
}

function Resolve-SHIRNodeMapping($Nodes, $NodeVMMap) {
    $registered = Get-SHIRNodeIndex $Nodes
    $mapping = @{}
    foreach ($key in $NodeVMMap.psbase.Keys) {
        if ($mapping.ContainsKey($key)) { throw 'Ambiguous node mapping.' }
        Assert-SHIRResourceName VM $NodeVMMap[$key]
        if (!$registered.ContainsKey($key)) { throw 'Invalid node or mapped VM.' }
        $mapping[$key] = $NodeVMMap[$key]
    }
    return $mapping
}

function Copy-SHIRVMSnapshot($VM) {
    if ($null -eq $VM) { return }
    # Keep the returned node and primary observations independently editable.
    $copy = $VM.PSObject.Copy()
    if ($VM.IO) {
        $copy.IO = @{}
        foreach ($name in $VM.IO.Keys) { $copy.IO[$name] = $VM.IO[$name].PSObject.Copy() }
    }
    if ($VM.AvailableMemory) { $copy.AvailableMemory = $VM.AvailableMemory.PSObject.Copy() }
    if ($null -ne $VM.CollectionErrors) {
        $copy.CollectionErrors = @(foreach ($issue in $VM.CollectionErrors) { $issue.Clone() })
    }
    return $copy
}

function Test-SHIRMappedVM {
    param($VM, $Minimum, $Maximum, [switch]$AllowIncomplete)
    # Declared gaps permit sparse reads. They cannot explain impossible counts or missing values for observed samples.
    if ($null -eq $VM -or $VM -is [array]) { return $false }
    if ($null -ne $VM.Power -and ($VM.Power -isnot [string] -or !$VM.Power.Trim())) { return $false }
    if (!$AllowIncomplete -and (!$VM.Power -or $VM.CPUSamples -lt $Minimum -or
            @($VM.CollectionErrors | Where-Object { $_.Metric -ne 'Available Memory Bytes' }).Count)) { return $false }
    if ($AllowIncomplete -and $VM.CollectionErrors.Metric -contains 'VM' -and $null -eq $VM.CPUSamples) {
        return $null -eq $VM.PeakCPU -and $null -eq $VM.IO -and $null -eq $VM.Power
    }
    if (!(Test-SHIRVMMeasurement $VM.CPUSamples $VM.PeakCPU $Maximum) -or $VM.PeakCPU -gt 100) { return $false }
    foreach ($counter in 'Disk Read Bytes', 'Disk Write Bytes', 'Network In Total', 'Network Out Total') {
        $io = $VM.IO.$counter
        if (!(Test-SHIRVMMeasurement $io.Samples $io.Bytes $Maximum) -or (!$AllowIncomplete -and $io.Samples -lt $Minimum)) { return $false }
    }
    return $true
}

function Add-SHIRNodeEvidence {
    param($Report, $Target, $NodeVMMap, $VMResourceGroup)

    # A failed inventory read does not establish that a configured map is invalid.
    if ($Report.CollectionErrors.Metric -contains 'Nodes') {
        $Report.Requested.NodeWorkload = $true
        $Report | Add-Member -NotePropertyName NodeWorkload -NotePropertyValue @()
        $Report.Gaps += 'Node workload'
        return
    }

    # This daily request already supplies one context, VM group and time window.
    # Reuse only its primary snapshot, including failures. Do not cache across reports.
    $primary = @{}
    $remaining = Resolve-SHIRNodeMapping $Report.Nodes $NodeVMMap
    foreach ($name in @($remaining.psbase.Keys)) {
        if ($remaining[$name] -eq $Report.VMName) {
            $primary[$name] = $remaining[$name]
            $remaining.Remove($name)
        }
    }
    $workloads = @(Get-SHIRNodeWorkload @target -Nodes $Report.Nodes -End $Report.EndUtc -NodeVMMap $remaining -VMResourceGroup $VMResourceGroup)
    $Report.Requested.NodeWorkload = $true
    $Report | Add-Member -NotePropertyName NodeWorkload -NotePropertyValue $workloads
    if (!$workloads -or $workloads.Verified -contains $false) { $Report.Gaps += 'Node workload' }
    $minimum = Get-SHIRMinimumSampleCount $Report.Hours
    foreach ($row in $workloads) {
        if ($primary.ContainsKey($row.Node)) {
            $row.VMName = $primary[$row.Node]
            $row.VM = Copy-SHIRVMSnapshot $Report.VM
        }
        if ($row.VMName -and !(Test-SHIRMappedVM $row.VM $minimum ($Report.Hours * 60))) {
            $Report.Gaps += 'Mapped node VM'
        }
    }
}

function Add-SHIRHistoryEvidence {
    param($Report, $History, $BaselineDays, $VMCPUWarning, $QueueWarning)

    $end = $Report.EndUtc
    $comparisonKey = $Report.ComparisonProfile
    $priorDays = @(foreach ($old in $History) {
            if ($old.Target -ne $Report.Target -or $old.Runtime -ne $Report.Runtime -or $old.Hours -ne 24) { continue }
            $cutoff = ConvertTo-SHIRUtcDate $old.EndUtc
            if ($null -eq $cutoff) { continue }
            $age = ($end - $cutoff).TotalDays
            if ($age -ge 1 -and $age -le $BaselineDays -and $age -eq [math]::Floor($age)) { $old }
        })
    $History = @($priorDays | Where-Object { Test-SHIRComparisonProfile $_.ComparisonProfile $comparisonKey })
    $trend = @(Get-SHIRTrend $Report $History -Days $BaselineDays)
    $Report | Add-Member -NotePropertyName Trends -NotePropertyValue $trend
    $previous = $priorDays | Where-Object { (ConvertTo-SHIRUtcDate $_.EndUtc) -eq $end.AddDays(-1) } | Select-Object -First 1
    $Report | Add-Member -NotePropertyName Drift -NotePropertyValue ([pscustomobject]@{
            HasPrevious = [bool]$previous
            Changes     = @(Get-SHIRDrift $Report $previous)
        })
    if ($Report.Requested.Pipeline) {
        $Report | Add-Member -NotePropertyName TransferAnomalies -NotePropertyValue @(Get-SHIRTransferAnomaly $Report $History)
    }
    if ($Report.Requested.Capacity) {
        $outlook = @(Get-SHIROutlook $Report $History $VMCPUWarning $QueueWarning)
        $Report | Add-Member -NotePropertyName Outlook -NotePropertyValue $outlook
    }
    $History
}

function Test-SHIRComparisonProfile($Left, $Right) {
    # The v2 positional profile contains numbers and case-insensitive identifiers
    # (group, VM, drive labels and node names). Ignore only ordinal case differences.
    if ($null -eq $Left) { return $null -eq $Right }
    $Left -is [string] -and $Right -is [string] -and $Left.Equals($Right, [StringComparison]::OrdinalIgnoreCase)
}

function Get-SHIRHistoryPipeline($Day) {
    # Older snapshots can count the same run twice yet still claim complete
    # inspection. Exclude their pipeline figures without losing independent signals.
    $p = $Day.Pipeline
    if (!$p -or !(Test-SHIRPipelineWindow $Day)) { return }
    if (!$p.Incomplete -and $Day.Gaps -notcontains 'Pipeline detail incomplete' -and
        (Test-SHIRFactoryEvidence $p -CheckCopies -ReportEnd $Day.EndUtc)) { return $p }
    # A missing inspection invalidates transfer comparisons, but the factory
    # outcomes can still be independently reconciled. Never edit a saved day.
    if (Test-SHIRFactoryEvidence $p -ReportEnd $Day.EndUtc) {
        @{
            Incomplete = $true
            FactorySucceeded = $p.FactorySucceeded
            FactoryFailures = $p.FactoryFailures
            SuccessPercent = $p.SuccessPercent
        }
    }
}

function Test-SHIRHistoryMinute($Day, $Row) {
    # Check each signal separately. An unusable queue peak need not discard CPU history.
    if ($Row.Verified -isnot [bool] -or !$Row.Verified -or $Row.Invalid -or
        !(Test-SHIRMeasurement $Row.Samples -Whole) -or $Row.Samples -lt (Get-SHIRMinimumSampleCount 24) -or
        $Row.Samples -gt 1440 -or $Day.Assessment.Missing -contains $Row.Name -or
        $Day.Assessment.Missing -contains "$($Row.Name) validity") { return $false }
    # Standalone callers may supply only the statistic they need. Daily snapshots
    # carry the whole range, including a count of rejected observations.
    if ($Day.Schema -eq 2 -and ($Row.Definition -cne 'minute-v1' -or !(Test-SHIRMeasurement $Row.Invalid -Whole))) { return $false }
    if ($Day.Schema -eq 2 -or ($null -ne $Row.Min -and $null -ne $Row.Mean -and $null -ne $Row.Max)) {
        if (!(Test-SHIRMetricRange $Row 1440)) { return $false }
        if ($Row.Name -eq 'CpuPercentage' -and $Row.Min -eq $Row.Max) { return $false }
    }
    return $true
}

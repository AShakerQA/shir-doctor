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

function Test-SHIRNodeInventory {
    param($Report, [switch]$RequireNames)
    if (!$Report.Nodes -or $Report.CollectionErrors.Metric -contains 'Nodes') { return $false }
    foreach ($node in $Report.Nodes) {
        if ($node.Status -isnot [string] -or !$node.Status.Trim()) { return $false }
    }
    # Legacy standalone sizing and audit calls can supply anonymous status rows.
    # Policy evaluation and daily reports always need explicit, unique identities.
    if (!$RequireNames -and !$Report.Schema -and !($Report.Nodes | Where-Object { $null -ne $_.Name })) { return $true }
    try { $null = Get-SHIRNodeIndex $Report.Nodes }
    catch { return $false }
    return $true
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

function Test-SHIRMappedVM($VM, $Minimum) {
    if ($VM.Power -isnot [string] -or !$VM.Power.Trim() -or !(Test-SHIRMeasurement $VM.CPUSamples -Whole) -or
        $VM.CPUSamples -lt $Minimum -or @($VM.CollectionErrors | Where-Object { $_.Metric -ne 'Available Memory Bytes' }).Count) { return $false }
    foreach ($counter in 'Disk Read Bytes', 'Disk Write Bytes', 'Network In Total', 'Network Out Total') {
        $samples = $VM.IO.$counter.Samples
        if (!(Test-SHIRMeasurement $samples -Whole) -or $samples -lt $Minimum) { return $false }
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
        if ($row.VMName -and !(Test-SHIRMappedVM $row.VM $minimum)) {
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
    $History = @($priorDays | Where-Object { [object]::Equals($_.ComparisonProfile, $comparisonKey) })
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

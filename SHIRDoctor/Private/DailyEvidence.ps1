function Resolve-SHIRNodeMapping($Nodes, $NodeVMMap) {
    $mapping = @{}
    foreach ($key in $NodeVMMap.psbase.Keys) {
        if ($mapping.ContainsKey($key)) { throw 'Ambiguous node mapping.' }
        Assert-SHIRResourceName VM $NodeVMMap[$key]
        if ($key -notin $Nodes.Name) { throw 'Invalid node or mapped VM.' }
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

function Add-SHIRNodeEvidence {
    param($Report, $Target, $NodeVMMap, $VMResourceGroup)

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
        if ($row.VMName -and (!$row.VM.Power -or $row.VM.CPUSamples -lt $minimum -or
                @($row.VM.IO.Values | Where-Object { $_.Samples -lt $minimum }).Count -or
                @($row.VM.CollectionErrors | Where-Object { $_.Metric -ne 'Available Memory Bytes' }).Count)) {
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
            $age = ($end - ([datetimeoffset]$old.EndUtc).UtcDateTime).TotalDays
            if ($age -ge 1 -and $age -le $BaselineDays -and $age -eq [math]::Floor($age)) { $old }
        })
    $History = @($priorDays | Where-Object { $_.ComparisonProfile -eq $comparisonKey })
    $trend = @(Get-SHIRTrend $Report $History -Days $BaselineDays)
    $Report | Add-Member -NotePropertyName Trends -NotePropertyValue $trend
    $previous = $priorDays | Where-Object { ([datetimeoffset]$_.EndUtc).UtcDateTime -eq $end.AddDays(-1) } | Select-Object -First 1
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

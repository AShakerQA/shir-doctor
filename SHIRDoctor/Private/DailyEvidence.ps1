function Add-SHIRNodeEvidence {
    param($Report, $Target, $NodeVMMap, $VMResourceGroup)

    $workloads = @(Get-SHIRNodeWorkload @target -Nodes $Report.Nodes -End $Report.EndUtc -NodeVMMap $NodeVMMap -VMResourceGroup $VMResourceGroup)
    $Report.Requested.NodeWorkload = $true
    $Report | Add-Member -NotePropertyName NodeWorkload -NotePropertyValue $workloads
    if (!$workloads -or $workloads.Verified -contains $false) { $Report.Gaps += 'Node workload' }
    $minimum = Get-SHIRMinimumSampleCount $Report.Hours
    foreach ($row in $workloads) {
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

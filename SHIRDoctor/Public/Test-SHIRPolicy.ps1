function Test-SHIRPolicy {
    <#
    .SYNOPSIS
    Evaluate a thresholds object independently of the default health assessment.
    .EXAMPLE
    Test-SHIRPolicy $report @{thresholds=@{minimumOnlineNodes=2}}
    #>
    param(
        [Parameter(Mandatory)]$Report,
        [Parameter(Mandatory)][hashtable]$Policy,
        [string[]]$GuestVolumes
    )
    Assert-SHIRPolicy $Policy
    $p = $Report.Pipeline
    foreach ($key in $Policy.thresholds.psbase.Keys | Sort-Object) {
        $limit = $Policy.thresholds[$key]
        $value = $null
        switch ($key) {
            cpuWarningPercent {
                if ($Report.VM.CPUSamples -ge (Get-SHIRMinimumSampleCount $Report.Hours) -and $Report.VM.CollectionErrors.Metric -notcontains 'Percentage CPU') { $value = $Report.VM.PeakCPU }
            }
            minimumOnlineNodes {
                if (Test-SHIRNodeInventory $Report -RequireNames) {
                    $value = @($Report.Nodes | Where-Object { Test-SHIROnlineStatus $_.Status }).Count
                }
            }
            maximumFailurePercent {
                # Standalone callers may supply untyped summaries. Check both
                # counts before addition so text cannot change the denominator.
                if ((Test-SHIRMeasurement $p.FactorySucceeded -Whole) -and
                    (Test-SHIRMeasurement $p.FactoryFailures -Whole) -and
                    (Test-SHIRPipelineWindow $Report) -and (Test-SHIRFactoryEvidence $p)) {
                    $finished = [double]$p.FactorySucceeded + $p.FactoryFailures
                    if ($finished -gt 0 -and ($null -eq $p.FactoryRuns -or
                        ((Test-SHIRMeasurement $p.FactoryRuns -Whole) -and $finished -le $p.FactoryRuns))) {
                        $value = 100.0 * $p.FactoryFailures / $finished
                    }
                }
            }
            maximumQueueSeconds {
                if ($p.Copies -and (Test-SHIRPipelineWindow $Report)) {
                    # Missing measurements can conceal a larger maximum, but
                    # cannot undo an observed breach of an upper bound.
                    $partial = [bool]$p.Incomplete
                    $peak = $null
                    foreach ($copy in $p.Copies) {
                        $seconds = $copy.QueueSeconds
                        if (!(Test-SHIRMeasurement $seconds)) { $partial = $true; continue }
                        if ($null -eq $peak -or $seconds -gt $peak) { $peak = $seconds }
                    }
                    if (!$partial -or $peak -gt $limit) { $value = $peak }
                }
            }
            minimumMemoryMB {
                $value = ($Report.Guest.Counters | Where-Object { $_.Signal -eq 'Memory' -and $_.Sufficient } | Measure-Object MinimumMB -Minimum).Minimum
            }
            minimumDiskFreeGB {
                $mins = @(foreach ($drive in $GuestVolumes) {
                        $rows = @($Report.Guest.Counters | Where-Object { $_.Signal -eq 'Disk' -and $_.Sufficient -and $_.Volume -eq $drive -and $null -ne $_.MinimumMB })
                        if ($rows) { ($rows | Measure-Object MinimumMB -Minimum).Minimum }
                    })
                if ($mins.Count -and $mins.Count -eq $GuestVolumes.Count) { $value = ($mins | Measure-Object -Minimum).Minimum / 1024 }
            }
        }
        [pscustomobject]@{
            Rule     = $key
            Limit    = $limit
            Observed = $value
            State    = Get-SHIRPolicyState $key $value $limit
        }
    }
}

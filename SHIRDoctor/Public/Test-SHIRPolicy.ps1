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
    if ($null -ne $GuestVolumes) { $GuestVolumes = @(Resolve-SHIRGuestVolume $GuestVolumes) }
    if ($Policy.thresholds.ContainsKey('minimumMemoryMB') -or $Policy.thresholds.ContainsKey('minimumDiskFreeGB')) {
        $guest = Get-SHIRGuestEvidence $Report
    }
    $p = $Report.Pipeline
    foreach ($key in $Policy.thresholds.psbase.Keys | Sort-Object) {
        $limit = $Policy.thresholds[$key]
        $value = $null
        $shortfall = $false
        switch ($key) {
            cpuWarningPercent {
                $vm = $Report.VM
                if ((Test-SHIRCPUAgreement $Report) -and (Test-SHIRMeasurement $Report.Hours -Whole) -and $Report.Hours -ge 1 -and $Report.Hours -le 168 -and
                    (Test-SHIRMeasurement $vm.CPUSamples -Whole) -and $vm.CPUSamples -gt 0 -and $vm.CPUSamples -le 60 * $Report.Hours -and
                    (Test-SHIRMeasurement $vm.PeakCPU) -and $vm.PeakCPU -le 100) {
                    $covered = $vm.CPUSamples -ge (Get-SHIRMinimumSampleCount $Report.Hours) -and
                        $vm.CollectionErrors.Metric -notcontains 'Percentage CPU' -and (Test-SHIRVMCPUProfile $vm)
                    if ($covered -or $vm.PeakCPU -gt $limit) { $value = $vm.PeakCPU }
                }
            }
            minimumOnlineNodes {
                $inventory = Get-SHIRNodeInventory $Report -RequireNames
                $value = $inventory.Exact
                $shortfall = $null -ne $inventory -and $inventory.Maximum -lt $limit
            }
            maximumFailurePercent {
                # Standalone callers may supply untyped summaries. Check both
                # counts before addition so text cannot change the denominator.
                if ((Test-SHIRMeasurement $p.FactorySucceeded -Whole) -and
                    (Test-SHIRMeasurement $p.FactoryFailures -Whole) -and
                    (Test-SHIRPipelineWindow $Report) -and (Test-SHIRFactoryEvidence $p -ReportEnd $Report.EndUtc)) {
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
                    $partial = $p.Incomplete -or $Report.Gaps -contains 'Pipeline detail incomplete'
                    $peak = $null
                    $cutoff = ConvertTo-SHIRUtcDate ($p.WindowEnd ?? $Report.EndUtc)
                    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
                    foreach ($copy in $p.Copies) {
                        $seconds = $copy.QueueSeconds
                        if (!(Test-SHIRMeasurement $seconds)) { $partial = $true; continue }
                        # A breach can survive incomplete inspection, but a row
                        # outside this window cannot establish a breach here.
                        if ($seconds -gt $limit -and
                            (!(Test-SHIRFieldSpelling $copy $script:shirCopyFields) -or
                            !(Test-SHIRCopyEvidence $copy $null $seen $cutoff -WithoutParent))) {
                            $partial = $true
                            continue
                        }
                        if ($null -eq $peak -or $seconds -gt $peak) { $peak = $seconds }
                    }
                    # Missing measurements cannot erase a proved breach. Supplied
                    # attribution, however, must support the observed copy.
                    if ($peak -gt $limit -and ($null -ne $p.ObservedRuns -or $null -ne $p.RunBreakdowns)) {
                        $evidence = @{ Copies=$p.Copies; ObservedRuns=$p.ObservedRuns; RunBreakdowns=$p.RunBreakdowns }
                        foreach ($field in "FactoryRuns","FactorySucceeded","FactoryFailures","FactoryInProgress","FactoryCancelled") {
                            $evidence[$field] = $p.$field
                        }
                        if (!(Test-SHIRFactoryEvidence $evidence -CheckCopies -ReportEnd $cutoff)) { break }
                    }
                    if ($peak -gt $limit -or (!$partial -and (Test-SHIRFactoryEvidence $p -CheckCopies -ReportEnd $Report.EndUtc) -and
                        (Test-SHIRQueuePercentile $p))) { $value = $peak }
                }
            }
            minimumMemoryMB {
                $memory = Get-SHIRGuestPolicyEvidence $guest Memory
                if ($memory.Complete -or $memory.MinimumMB -lt $limit) { $value = $memory.MinimumMB }
            }
            minimumDiskFreeGB {
                $disk = Get-SHIRGuestPolicyEvidence $guest Disk $GuestVolumes
                if ($null -ne $disk.MinimumMB -and ($disk.Complete -or $disk.MinimumMB -lt 1024 * $limit)) {
                    $value = $disk.MinimumMB / 1024
                }
            }
        }
        [pscustomobject]@{
            Rule     = $key
            Limit    = $limit
            Observed = $value
            State    = if ($shortfall) { 'Breach' } else { Get-SHIRPolicyState $key $value $limit }
        }
    }
}

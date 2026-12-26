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
                if ($Report.Nodes) { $value = @($Report.Nodes | Where-Object Status -EQ Online).Count }
            }
            maximumFailurePercent {
                $finished = $p.FactorySucceeded + $p.FactoryFailures
                if ($finished -gt 0) { $value = 100.0 * $p.FactoryFailures / $finished }
            }
            maximumQueueSeconds {
                if ($p.Copies -and !$p.Incomplete -and !@($p.Copies | Where-Object { $null -eq $_.QueueSeconds }).Count) {
                    $value = ($p.Copies | Measure-Object QueueSeconds -Maximum).Maximum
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
        $state = if ($null -eq $value) { 'Unknown' }
        elseif ($key -like 'minimum*') { if ($value -lt $limit) { 'Breach' } else { 'Pass' } }
        elseif ($value -gt $limit) { 'Breach' } else { 'Pass' }
        [pscustomobject]@{
            Rule     = $key
            Limit    = $limit
            Observed = $value
            State    = $state
        }
    }
}

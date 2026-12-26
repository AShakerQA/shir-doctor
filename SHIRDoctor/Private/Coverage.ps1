function Get-SHIRCoverage($Report, $IncludeActivityLog) {
    function Format-CoverageRow($Signal, $Requested, $Observed, $Partial, $Unreliable, $Use, $Check) {
        $state = if (!$Requested) { 'Skipped' } elseif ($Unreliable) { 'Unreliable' } elseif (!$Observed) { 'Missing' } elseif ($Partial) { 'Partial' } else { 'Available' }
        [pscustomobject]@{
            Signal    = $Signal
            State     = $state
            Purpose   = $Use
            NextCheck = $(if ($state -notin 'Skipped', 'Available') { $Check })
        }
    }
    $request = $Report.Requested
    $vm = $Report.VM
    $min = (Get-SHIRMinimumSampleCount $Report.Hours)
    foreach ($row in $Report.Assessment.Summary) {
        $flat = $row.Name -eq 'CpuPercentage' -and $row.Samples -ge 60 -and $row.Min -eq $row.Max
        Format-CoverageRow $row.Name $true $row.Samples (!$row.Verified) ($flat -or $row.Invalid) 'Runtime load and availability' 'Compare ADF metrics and local SHIR counter evidence.'
    }
    Format-CoverageRow VMCPU $request.VM $vm.CPUSamples ($vm.CPUSamples -lt $min) ($vm.CPUSamples -and 'Percentage CPU' -in $vm.CollectionErrors.Metric) 'Host pressure' 'Check VM scope and CPU samples.'
    Format-CoverageRow VMMemory $request.VM $vm.AvailableMemory.Samples ($vm.AvailableMemory.Samples -lt $min) ($vm.AvailableMemory.Samples -and 'Available Memory Bytes' -in $vm.CollectionErrors.Metric) 'Memory headroom' 'Check memory metric support and guest counters.'
    foreach ($signal in 'Disk', 'Memory') {
        $rows = @($Report.Guest.Counters | Where-Object Signal -EQ $signal)
        $partial = $rows.Sufficient -contains $false -or ($Report.Gaps -like "Guest threshold coverage for $signal*")
        Format-CoverageRow "Guest$signal" $request.Guest $rows.Count $partial $false 'Guest capacity' 'Check workspace access, collection rules and selected volumes.'
    }
    $p = $Report.Pipeline
    Format-CoverageRow FactoryRuns $request.Pipeline $p $false $false 'Factory outcomes' 'Check factory run query access.'
    Format-CoverageRow ActivityDetails $request.Pipeline $p.RunsInspected $p.Incomplete $false 'Transfer attribution' 'Check for recent runs, activity access and inspection limit.'
    Format-CoverageRow ActivityLog $IncludeActivityLog ($Report.Timeline.Errors.Count -lt (1 + [int]$request.VM) -or $Report.Timeline.Errors -like '*/Limit') ([bool]$Report.Timeline.Errors) $false 'Control plane events' 'Check activity log access and record limits.'
}

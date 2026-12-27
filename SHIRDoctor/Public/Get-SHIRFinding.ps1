function Get-SHIRFinding {
    <#
    .SYNOPSIS
    Explain report evidence without asserting a root cause or changing infrastructure.
    .EXAMPLE
    Get-SHIRFinding -Report $report
    #>
    param([Parameter(Mandatory)]$Report, [ValidateRange(0, 100)][double]$FailurePercent = 5)
    function Format-Finding($Id, $Severity, $Title, $Evidence, $Recommendation) {
        [pscustomobject][ordered]@{
            RuleId             = $Id
            Severity           = $Severity
            Title              = $Title
            Evidence           = $Evidence
            Recommendation     = $Recommendation
            RootCauseConfirmed = $false
        }
    }
    $assessment = $Report.Assessment
    $cpu = $assessment.Summary | Where-Object Name -EQ CpuPercentage
    $memory = $assessment.Summary | Where-Object Name -EQ AvailableMemory
    $inventory = Get-SHIRNodeInventory $Report
    if ($cpu.Samples -ge 60 -and $null -ne $cpu.Min -and $cpu.Min -eq $cpu.Max) {
        Format-Finding SHIR001 Warning 'Flat runtime CPU' @{
            Percent = $cpu.Min
            Minutes = $cpu.Samples
        } 'Compare with Azure Monitor and check local performance counters.'
        if ($Report.Nodes.Count -eq 1 -and (Test-SHIRCPUAgreement $Report) -and $null -ne $Report.VM.PeakCPU -and $cpu.Min -gt $Report.VM.PeakCPU) {
            Format-Finding SHIR003 Warning 'Runtime CPU exceeds mapped VM peak' @{
                Runtime         = $cpu.Min
                VM              = $Report.VM.PeakCPU
                ObservedMinutes = $Report.VM.CPUSamples
            } 'Verify the VM mapping, sampling window and SHIR event log before sizing.'
        }
    }
    if ($memory.Invalid -gt 0) {
        Format-Finding SHIR002 Warning 'Rejected runtime memory readings' @{
            Rejected = $memory.Invalid
        } 'Check the host counters and Integration Runtime log. Verify service access separately.'
    }
    if ($inventory.Exact -eq 1) {
        Format-Finding SHIR004 Advisory 'One online node' @{
            Online = 1
            Registered = $Report.Nodes.Count
        } 'Review failover requirements and recovery time.'
    }
    if ($Report.Capacity.State -eq 'SustainedPressure' -and (Test-SHIRPressureEvidence $Report)) {
        Format-Finding SHIR005 Warning 'Sustained queued pressure' @{
            Minutes = $Report.Capacity.SustainedMinutes
        } 'Inspect concurrent work and schedule overlap before resizing.'
    }
    $version = Get-SHIRVersionSummary $Report.Nodes
    if ($version.Consistent -eq $false) {
        Format-Finding SHIR006 Advisory 'Different node versions' @{
            Versions = $version.Versions
        } 'Check whether a rolling upgrade is in progress.'
    }
    foreach ($violation in Get-SHIRGuestViolation $Report) {
        $code = if ($violation.Signal -eq 'Memory') { 'VM001' } else { 'VM002' }
        Format-Finding $code Warning "$($violation.Signal) below $($violation.ThresholdMB) MB" $violation 'Check the current guest counter and the duration of low headroom.'
    }
    $pipeline = $Report.Pipeline
    $failureRate = $null
    if ((Test-SHIRMeasurement $pipeline.FactoryFailures -Whole) -and $pipeline.FactoryFailures -gt 0 -and (Test-SHIRFactoryEvidence $pipeline -ReportEnd $Report.EndUtc)) {
        if (Test-SHIRMeasurement $pipeline.FactorySucceeded -Whole) {
            $failureRate = 100.0 * $pipeline.FactoryFailures / ($pipeline.FactoryFailures + $pipeline.FactorySucceeded)
        }
        elseif ($null -eq $pipeline.FactorySucceeded -and (Test-SHIRMeasurement $pipeline.SuccessPercent)) {
            # A legacy two-decimal success rate has up to 0.005 percentage points of rounding error.
            # Only warn if the lower bound still reaches the threshold.
            $failureRate = [math]::Max(0.0, 100.0 - $pipeline.SuccessPercent - 0.005)
        }
    }
    if ($null -ne $failureRate -and $failureRate -ge $FailurePercent) {
        Format-Finding ADF001 Warning 'Factory failure threshold reached' @{
            Failures  = $pipeline.FactoryFailures
            Succeeded = $pipeline.FactorySucceeded
            Threshold = $FailurePercent
        } 'Inspect failed runs in ADF Studio and confirm runtime attribution.'
    }
    foreach ($trend in $Report.Trends) {
        if ($trend.Name -eq 'WeightedBytesPerSecond' -and $trend.State -eq 'Regression') {
            Format-Finding ADF002 Warning 'Lower weighted write rate' @{
                ChangePercent = $trend.ChangePercent
                Days = $trend.Days
            } 'Compare payload sizes, copy roles and endpoints for similar work.'
        }
    }
    $missing = @($Report.Gaps ?? $assessment.Missing ?? @())
    if ($missing.Count) {
        $advice = 'Review collection errors and run Test-SHIRPrerequisite.'
        if ($Report.CollectionErrors.Code -contains 'MissingCommand' -or
            $Report.NodeWorkload.Metrics.Code -contains 'MissingCommand' -or
            $Report.NodeWorkload.VM.CollectionErrors.Code -contains 'MissingCommand' -or
            $missing -contains 'Pipeline query failed (MissingCommand)' -or $pipeline.InspectionErrors.MissingCommand -or
            $Report.Guest.QueryErrors.Perf -eq 'MissingCommand' -or $Report.Guest.QueryErrors.InsightsMetrics -eq 'MissingCommand' -or
            $Report.Dependencies.Errors -like '*/MissingCommand' -or $Report.Timeline.Errors -like '*/MissingCommand') {
            $usesVM = $Report.Requested.VM -or ($Report.NodeWorkload | Where-Object VMName)
            $modules = Get-SHIRAzModuleName $usesVM $Report.Requested.Guest
            $advice = "Azure command unavailable. Check $($modules -join ', ') on the runner. Install missing modules from your approved source and rerun Test-SHIRPrerequisite."
        }
        Format-Finding DATA001 Warning 'Incomplete evidence' @{
            Gaps = $missing
        } $advice
    }
    if ($assessment.Critical) {
        Format-Finding OPS001 Critical 'Critical infrastructure observation' @{
            Reasons = $assessment.Critical
        } 'Confirm node and VM availability and follow the incident procedure.'
    }
}

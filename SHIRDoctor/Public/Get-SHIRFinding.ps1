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
    $a = $Report.Assessment
    $cpu = $a.Summary | Where-Object Name -EQ CpuPercentage
    $memory = $a.Summary | Where-Object Name -EQ AvailableMemory
    $online = @($Report.Nodes | Where-Object Status -EQ Online)
    if ($cpu.Samples -ge 60 -and $null -ne $cpu.Min -and $cpu.Min -eq $cpu.Max) {
        Format-Finding SHIR001 Warning 'Flat runtime CPU' @{Percent = $cpu.Min; Minutes = $cpu.Samples } 'Compare with Azure Monitor and check local performance counters.'
        if ($Report.Nodes.Count -eq 1 -and $null -ne $Report.VM.PeakCPU -and $cpu.Min -gt $Report.VM.PeakCPU) {
            Format-Finding SHIR003 Warning 'Runtime CPU exceeds mapped VM peak' @{
                Runtime         = $cpu.Min
                VM              = $Report.VM.PeakCPU
                ObservedMinutes = $Report.VM.CPUSamples
            } 'Verify the VM mapping, sampling window and SHIR event log before sizing.'
        }
    }
    if ($memory.Invalid -gt 0) {
        Format-Finding SHIR002 Warning 'Rejected runtime memory readings' @{Rejected = $memory.Invalid } 'Check the host counters and Integration Runtime log. Verify service access separately.'
    }
    if ($online.Count -eq 1) {
        Format-Finding SHIR004 Advisory 'One online node' @{Online = 1; Registered = $Report.Nodes.Count } 'Review failover requirements and recovery time.'
    }
    if ($Report.Capacity.State -eq 'SustainedPressure') {
        Format-Finding SHIR005 Warning 'Sustained queued pressure' @{Minutes = $Report.Capacity.SustainedMinutes } 'Inspect concurrent work and schedule overlap before resizing.'
    }
    $versions = @($Report.Nodes.Version | Where-Object { $_ } | Sort-Object -Unique)
    if ($versions.Count -gt 1) {
        Format-Finding SHIR006 Advisory 'Different node versions' @{Versions = $versions } 'Check whether a rolling upgrade is in progress.'
    }
    foreach ($violation in $Report.GuestViolations) {
        $code = if ($violation.Signal -eq 'Memory') { 'VM001' } else { 'VM002' }
        Format-Finding $code Warning "$($violation.Signal) below $($violation.ThresholdMB) MB" $violation 'Check the current guest counter and the duration of low headroom.'
    }
    $p = $Report.Pipeline
    if ($p.FactoryFailures -gt 0 -and $null -ne $p.SuccessPercent -and (100 - $p.SuccessPercent) -ge $FailurePercent) {
        Format-Finding ADF001 Warning 'Factory failure threshold reached' @{
            Failures  = $p.FactoryFailures
            Succeeded = $p.FactorySucceeded
            Threshold = $FailurePercent
        } 'Inspect failed runs in ADF Studio and confirm runtime attribution.'
    }
    foreach ($trend in $Report.Trends) {
        if ($trend.Name -eq 'WeightedBytesPerSecond' -and $trend.State -eq 'Regression') {
            Format-Finding ADF002 Warning 'Lower weighted write rate' @{ChangePercent = $trend.ChangePercent; Days = $trend.Days } 'Compare payload sizes, copy roles and endpoints for similar work.'
        }
    }
    $missing = @($Report.Gaps ?? $a.Missing ?? @())
    if ($missing.Count) {
        Format-Finding DATA001 Warning 'Incomplete evidence' @{Gaps = $missing } 'Review collection errors and run Test-SHIRPrerequisite.'
    }
    if ($a.Critical) {
        Format-Finding OPS001 Critical 'Critical infrastructure observation' @{Reasons = $a.Critical } 'Confirm node and VM availability and follow the incident procedure.'
    }
}

function Test-SHIRGate {
    <#
    .SYNOPSIS
    Return whether a health report satisfies the requested CI policy.
    .EXAMPLE
    Test-SHIRGate $report -FailOn Warning
    #>
    param([Parameter(Mandatory)]$Report,[ValidateSet('Critical','Warning')][string]$FailOn='Critical',[switch]$AllowPartial,[switch]$StrictTelemetry)
    if ($Report.PolicyResults.State -contains 'Breach') { return $false }
    $a = $Report.Assessment
    if ($StrictTelemetry -and ($a.Cautions -or $a.Missing)) { return $false }
    if (!$AllowPartial -and ($a.Missing -or $Report.Gaps)) { return $false }
    return ($a.Health -eq 'Healthy' -or ($a.Health -eq 'Warning' -and $FailOn -eq 'Critical'))
}

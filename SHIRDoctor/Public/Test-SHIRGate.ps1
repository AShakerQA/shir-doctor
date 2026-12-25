function Test-SHIRGate {
    <#
    .SYNOPSIS
    Return whether a health report satisfies the requested CI policy.
    .EXAMPLE
    Test-SHIRGate $report -FailOn Warning
    #>
    param([Parameter(Mandatory)]$Report,[ValidateSet('Critical','Warning')][string]$FailOn='Critical',[switch]$AllowPartial)
    $a = $Report.Assessment
    if (!$AllowPartial -and ($a.Missing -or $Report.Gaps)) { return $false }
    return ($a.Health -eq 'Healthy' -or ($a.Health -eq 'Warning' -and $FailOn -eq 'Critical'))
}

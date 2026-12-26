function Test-SHIRGate {
    <#
    .SYNOPSIS
    Return whether a health report satisfies the requested CI policy.
    .EXAMPLE
    Test-SHIRGate $report -FailOn Warning
    #>
    param(
        [Parameter(Mandatory)]$Report,
        [ValidateSet('Critical', 'Warning')][string]$FailOn = 'Critical',
        [switch]$AllowPartial,
        [switch]$StrictTelemetry
    )
    $assessment = $Report.Assessment
    if ($assessment.Health -isnot [string]) { return $false }
    if ($Report.PolicyResults.State -contains 'Breach') { return $false }
    if ($StrictTelemetry -and ($assessment.Cautions -or $assessment.Missing)) { return $false }

    # Schema 1 has no Complete flag. Both versions expose missing observations.
    $incomplete = $assessment.Missing -or $Report.Gaps -or $Report.Complete -eq $false
    if ($incomplete -and !$AllowPartial) { return $false }

    return $assessment.Health -eq 'Healthy' -or ($assessment.Health -eq 'Warning' -and $FailOn -eq 'Critical')
}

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
    if ($Report -is [array]) { return $false }
    $assessment = $Report.Assessment
    if ($assessment -is [array] -or $assessment.Health -isnot [string]) { return $false }
    if ($assessment.Critical -or ($assessment.Health -eq 'Healthy' -and $assessment.Warnings)) { return $false }
    if ($StrictTelemetry -and ($assessment.Cautions -or $assessment.Missing)) { return $false }

    # Legacy assessments may omit Schema and Complete. Daily reports must declare both.
    if ($null -ne $Report.Schema) {
        if ($Report.Schema -isnot [int] -and $Report.Schema -isnot [long]) { return $false }
        if ($Report.Schema -notin 1, 2) { return $false }
        if ($Report.Schema -eq 2 -and !(Test-SHIRDailyEvidence $Report)) { return $false }
    }
    if ($null -ne $Report.Complete -and $Report.Complete -isnot [bool]) { return $false }
    foreach ($result in $Report.PolicyResults) {
        if ($result.State -isnot [string]) { return $false }
        if ($result.State -eq 'Unknown' -and $AllowPartial -and !$Report.Complete) { continue }
        if ($result.State -ne 'Pass') { return $false }
    }
    $incomplete = $assessment.Missing -or $Report.Gaps -or $Report.Complete -eq $false
    if ($incomplete -and !$AllowPartial) { return $false }

    return $assessment.Health -eq 'Healthy' -or ($assessment.Health -eq 'Warning' -and $FailOn -eq 'Critical')
}

function Test-SHIRGate {
    <#
    .SYNOPSIS
    Return whether a health report satisfies the requested CI policy.
    .PARAMETER AllowPartial
    Permit declared gaps when the other gate checks pass. A policy may remain
    Unknown, but a confirmed breach, Critical or Unknown health, and conflicting
    evidence still block approval. This switch does not affect report generation.
    .EXAMPLE
    Test-SHIRGate $report -FailOn Warning
    #>
    param(
        [Parameter(Mandatory)]$Report,
        [ValidateSet('Critical', 'Warning')][string]$FailOn = 'Critical',
        [switch]$AllowPartial,
        [switch]$StrictTelemetry
    )
    if ($Report -is [array] -or $Report.CollectionErrors.Code -contains 'InvalidNodeIdentity') { return $false }
    $assessment = $Report.Assessment
    if ($assessment -is [array] -or $assessment.Health -isnot [string]) { return $false }
    if ($assessment.Health -cnotmatch '\A(?:Healthy|Warning)\z') { return $false }
    if ($assessment.Missing -contains 'Node identity') { return $false }
    if ($assessment.Critical -or ($assessment.Health -eq 'Healthy' -and $assessment.Warnings)) { return $false }
    if ($StrictTelemetry -and ($assessment.Cautions -or $assessment.Missing)) { return $false }

    # Legacy assessments may omit Schema and Complete. Daily reports must declare both.
    $fields = if ($Report -is [Collections.IDictionary]) { $Report.psbase.Keys } else { $Report.PSObject.Properties.Name }
    if ($fields -contains 'Schema') {
        if ($Report.Schema -isnot [int] -and $Report.Schema -isnot [long]) { return $false }
        if ($Report.Schema -notin 1, 2) { return $false }
        if ($Report.Schema -eq 2 -and !(Test-SHIRDailyEvidence $Report)) { return $false }
    }
    if ($Report.Schema -ne 2 -and ($fields -contains 'Requested' -or
        ($fields -contains 'ModuleVersion' -and $fields -contains 'StartUtc'))) { return $false }
    if ($null -ne $Report.Complete -and $Report.Complete -isnot [bool]) { return $false }
    foreach ($result in $Report.PolicyResults) {
        if ($result.State -isnot [string] -or $result.State -cnotmatch '\A(?:Pass|Unknown)\z') { return $false }
        if ($result.State -eq 'Unknown' -and (!$AllowPartial -or $Report.Complete)) { return $false }
    }
    $incomplete = $assessment.Missing -or $Report.Gaps -or $Report.Complete -eq $false
    if ($incomplete -and !$AllowPartial) { return $false }

    return $assessment.Health -eq 'Healthy' -or ($assessment.Health -eq 'Warning' -and $FailOn -eq 'Critical')
}

function Get-SHIRGuestThresholdResult {
    param($Counters, $MemoryMB, $DiskMB, $Volumes)
    $gaps = @()
    $breaches = @()
    $violations = @()
    $limits = @{}
    if ($MemoryMB) { $limits['Memory'] = $MemoryMB }
    if ($DiskMB) { foreach ($volume in $Volumes) { $limits["Disk/$volume"] = $DiskMB } }
    foreach ($name in $limits.Keys) {
        $rows = @($Counters | Where-Object {
                $key = if ($_.Signal -eq 'Disk') { "Disk/$($_.Volume)" } else { $_.Signal }
                $key -eq $name -and $null -ne $_.MinimumMB
            })
        if (!($rows | Where-Object Sufficient)) {
            $gaps += "Guest threshold coverage for $name"
        }
        if ($rows | Where-Object { [double]$_.MinimumMB -lt $limits[$name] }) {
            $breaches += "$name below $($limits[$name]) MB"
            $violations += [pscustomobject]@{
                Signal      = $name
                ThresholdMB = $limits[$name]
                MinimumMB   = ($rows | Measure-Object MinimumMB -Minimum).Minimum
            }
        }
    }
    @{Gaps = $gaps; Breaches = $breaches; Violations = $violations}
}

function Add-SHIRComponentHealth {
    param($Report, $MemoryMB, $DiskMB, $Volumes)
    $assessment = $Report.Assessment
    $telemetry = if ($assessment.Cautions -or $assessment.Missing) { 'Unverified' } else { 'Verified' }
    $guest = 'Skipped'
    $violations = @()
    if ($Report.Requested.Guest) {
        $guest = if (!$Report.Guest -or ($Report.Gaps -like 'Guest*')) { 'Unknown' } else { 'Observed' }
        $result = Get-SHIRGuestThresholdResult $Report.Guest.Counters $MemoryMB $DiskMB $Volumes
        $violations = $result.Violations
        if ($result.Gaps) {
            $Report.Gaps += $result.Gaps
            $Report.Complete = $false
            $guest = 'Unknown'
        }
        if ($result.Breaches) {
            $guest = 'Warning'
            $assessment.Warnings = @($assessment.Warnings) + $result.Breaches
            if ($assessment.Health -ne 'Critical') { $assessment.Health = 'Warning' }
        }
    }
    $Report | Add-Member -NotePropertyName GuestViolations -NotePropertyValue $violations
    $inventory = Get-SHIRNodeInventory $Report
    $nodes = if (!$inventory -or !$Report.Nodes) { 'Unknown' }
    elseif ($inventory.Maximum -lt $Report.Nodes.Count) { 'Review' }
    elseif ($null -eq $inventory.Exact) { 'Unknown' }
    else { 'Online' }

    $factory = if (!$Report.Requested.Pipeline) { 'Skipped' }
    elseif (!$Report.Pipeline -or $Report.Pipeline.InspectionErrors.InvalidRunStatus) { 'Unknown' }
    elseif ($Report.Pipeline.FactoryFailures) { 'Failures' }
    else { 'NoFailuresRecorded' }

    $components = [ordered]@{
        Nodes       = $nodes
        OnlineNodes = $inventory.Exact
        VM          = $(if (!$Report.Requested.VM) { 'Skipped' } elseif (!$Report.VM.Power) { 'Unknown' } else { $Report.VM.Power })
        Telemetry   = $telemetry
        Guest       = $guest
        Factory     = $factory
    }
    $Report | Add-Member -NotePropertyName Components -NotePropertyValue $components
}

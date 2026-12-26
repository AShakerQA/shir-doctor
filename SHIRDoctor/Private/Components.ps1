function Add-SHIRComponentHealth {
    param($Report, $MemoryMB, $DiskMB, $Volumes)
    $assessment = $Report.Assessment
    $telemetry = if ($assessment.Cautions -or $assessment.Missing) { 'Unverified' } else { 'Verified' }
    $guest = 'Skipped'
    $breaches = @()
    $violations = @()
    if ($Report.Requested.Guest) {
        $guest = if (!$Report.Guest -or ($Report.Gaps -like 'Guest*')) { 'Unknown' } else { 'Observed' }
        $limits = @{}
        if ($MemoryMB) { $limits['Memory'] = $MemoryMB }
        if ($DiskMB) { foreach ($volume in $Volumes) { $limits["Disk/$volume"] = $DiskMB } }
        foreach ($name in $limits.Keys) {
            $rows = @($Report.Guest.Counters | Where-Object {
                    $key = if ($_.Signal -eq 'Disk') { "Disk/$($_.Volume)" } else { $_.Signal }
                    $key -eq $name -and $null -ne $_.MinimumMB
                })
            if (!($rows | Where-Object Sufficient)) {
                $Report.Gaps += "Guest threshold coverage for $name"
                $Report.Complete = $false
                $guest = 'Unknown'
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
        if ($breaches) {
            $guest = 'Warning'
            $assessment.Warnings = @($assessment.Warnings) + $breaches
            if ($assessment.Health -ne 'Critical') { $assessment.Health = 'Warning' }
        }
    }
    $Report | Add-Member -NotePropertyName GuestViolations -NotePropertyValue $violations
    $nodes = if (!$Report.Nodes) { 'Unknown' }
    elseif (@($Report.Nodes | Where-Object Status -NE Online).Count) { 'Review' }
    else { 'Online' }

    $factory = if (!$Report.Requested.Pipeline) { 'Skipped' }
    elseif (!$Report.Pipeline) { 'Unknown' }
    elseif ($Report.Pipeline.FactoryFailures) { 'Failures' }
    else { 'NoFailuresRecorded' }

    $components = [ordered]@{
        Nodes     = $nodes
        VM        = $(if (!$Report.Requested.VM) { 'Skipped' } elseif (!$Report.VM.Power) { 'Unknown' } else { $Report.VM.Power })
        Telemetry = $telemetry
        Guest     = $guest
        Factory   = $factory
    }
    $Report | Add-Member -NotePropertyName Components -NotePropertyValue $components
}

function Assert-SHIRObjective($Objectives) {
    if ($Objectives -isnot [hashtable] -or !$Objectives.psbase.Count) { throw 'Use an objectives object.' }
    foreach ($key in $Objectives.psbase.Keys) {
        $v = $Objectives[$key]
        if (!(Test-SHIRExactName $key @('NodeAvailability', 'FactorySuccess', 'DeliverySuccess', 'ServiceLevels')) -or
            ($v -isnot [double] -and $v -isnot [int] -and $v -isnot [long] -and $v -isnot [decimal]) -or
            ![double]::IsFinite($v) -or $v -le 0 -or $v -gt 100) { throw 'Use known objectives with percentage targets above zero through 100.' }
    }
}

function Get-SHIRScorecard($Report, $Objectives) {
    $pipeline = $Report.Pipeline
    $availability = $Report.Availability
    $nodeSeries = @($Report.Assessment.Summary | Where-Object Name -EQ AvailableNodeNumber)
    $invalidAvailability = !(Test-SHIRAvailabilityBreakdown $Report) -or $nodeSeries.Count -gt 1 -or ($nodeSeries.Count -eq 1 -and
        (!$nodeSeries[0].Verified -or $nodeSeries[0].Invalid))
    $validWindow = $pipeline -and (Test-SHIRPipelineWindow $Report)
    $delivery = @($pipeline.Copies | Where-Object { 'Delivery'.Equals($_.Role) })
    $missed = 'Failed', 'Missing', 'Late', 'TooSlow', 'TooFewFiles'
    $serviceFailures = @($Report.ServiceLevels | Where-Object { $_.State -in $missed })
    $counts = [ordered]@{
        NodeAvailability = @(
            $availability.OnlineMinutes,
            $availability.ZeroMinutes,
            (!$availability -or $invalidAvailability -or $availability.MixedMinutes -or $availability.UnobservedMinutes)
        )
        FactorySuccess = @($pipeline.FactorySucceeded, $pipeline.FactoryFailures, (!$validWindow -or !(Test-SHIRFactoryEvidence $pipeline -ReportEnd $Report.EndUtc)))
        DeliverySuccess = @(
            @($delivery | Where-Object Status -EQ Succeeded).Count
            @($delivery | Where-Object Status -EQ Failed).Count
            (!$validWindow -or $pipeline.Incomplete -or !(Test-SHIRFactoryEvidence $pipeline -CheckCopies -ReportEnd $Report.EndUtc))
        )
        ServiceLevels = @(
            @($Report.ServiceLevels | Where-Object State -EQ Met).Count
            $serviceFailures.Count
            ($Report.ServiceLevels.State -contains 'Unknown')
        )
    }
    foreach ($name in $counts.Keys) {
        $good, $bad, $partial = $counts[$name]
        $total = [long]$good + [long]$bad
        $target = if ($Objectives) { $Objectives[$name] }
        if (!$total -and !$target -and $name -ne 'NodeAvailability') { continue }
        $rate = $remaining = $burn = $null
        $state = 'Unknown'
        if ($total) {
            $rate = 100.0 * $good / $total
            if (!$partial) {
                $state = 'Observed'
                if ($target) {
                    $allowed = $total * (100.0 - $target) / 100.0
                    $remaining = $allowed - $bad
                    if ($allowed -gt 0) { $burn = $bad / $allowed }
                    $state = if ($rate -ge $target) { 'Met' } else { 'Missed' }
                }
            }
        }
        [pscustomobject]@{
            Signal     = $name
            Good       = $good
            Total      = $total
            Percent    = $rate
            Target     = $target
            State      = $state
            BudgetLeft = $remaining
            Burn       = $burn
        }
    }
}

function Assert-SHIRObjective($Objectives) {
    if ($Objectives -isnot [hashtable] -or !$Objectives.psbase.Count) { throw 'Use an objectives object.' }
    foreach ($key in $Objectives.psbase.Keys) {
        $v = $Objectives[$key]
        if ($key -cnotin 'NodeAvailability', 'FactorySuccess', 'DeliverySuccess', 'ServiceLevels' -or
            ($v -isnot [double] -and $v -isnot [int] -and $v -isnot [long] -and $v -isnot [decimal]) -or
            ![double]::IsFinite($v) -or $v -le 0 -or $v -gt 100) { throw 'Use known objectives with percentage targets above zero through 100.' }
    }
}

function Get-SHIRScorecard($Report, $Objectives) {
    $p = $Report.Pipeline
    $a = $Report.Availability
    $delivery = @($p.Copies | Where-Object Role -EQ Delivery)
    $counts = [ordered]@{
        NodeAvailability = @($a.OnlineMinutes, $a.ZeroMinutes, (!$a -or $a.MixedMinutes -or $a.UnobservedMinutes))
        FactorySuccess   = @($p.FactorySucceeded, $p.FactoryFailures, (!$p))
        DeliverySuccess  = @(@($delivery | Where-Object Status -EQ Succeeded).Count, @($delivery | Where-Object Status -EQ Failed).Count, (!$p -or $p.Incomplete))
        ServiceLevels    = @(@($Report.ServiceLevels | Where-Object State -EQ Met).Count, @($Report.ServiceLevels | Where-Object { $_.State -in 'Failed', 'Missing', 'Late', 'TooSlow', 'TooFewFiles' }).Count, ($Report.ServiceLevels.State -contains 'Unknown'))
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

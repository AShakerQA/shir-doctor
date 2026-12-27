function Get-SHIRPlan {
    <#
    .SYNOPSIS
    Review matched capacity evidence and model user-supplied hourly rates.
    .EXAMPLE
    Get-SHIRPlan $report $history -CurrentHourlyRate 0.40 -AlternativeHourlyRate 0.32 -Currency GBP
    #>
    param(
        [Parameter(Mandatory)]$Report,
        [array]$History,
        [ValidateSet(7, 30)][int]$Days = 7,
        [ValidateRange(0, 1000000)][decimal]$CurrentHourlyRate,
        [ValidateRange(0, 1000000)][decimal]$AlternativeHourlyRate,
        [ValidatePattern('\A[A-Z]{3}\z')][string]$Currency,
        [ValidateRange(1, 744)][int]$MonthlyHours = 730
    )
    $rates = @{}
    foreach ($key in 'CurrentHourlyRate', 'AlternativeHourlyRate', 'Currency', 'MonthlyHours') {
        if ($PSBoundParameters.ContainsKey($key)) { $rates[$key] = $PSBoundParameters[$key] }
    }
    $cost = Get-SHIRCost @rates
    $known = Test-SHIRNodeInventory $Report
    $online = @(if ($known) { $Report.Nodes | Where-Object { Test-SHIROnlineStatus $_.Status } })
    $remaining = $null
    if ($online.Count -and !@($online | Where-Object { $_.Limit -le 0 -or $null -eq $_.Jobs -or $_.Jobs -lt 0 -or $_.Jobs -gt $_.Limit }).Count) {
        $limits = $online | Measure-Object Limit -Sum -Maximum
        $remaining = $limits.Sum - $limits.Maximum - ($online | Measure-Object Jobs -Sum).Sum
    }
    $resilience = if (!$known) { 'Unknown' } elseif (!$online.Count) { 'NoOnlineNodes' } elseif ($online.Count -eq 1) { 'SingleNode' }
    elseif ($null -eq $remaining) { 'Unknown' } elseif ($remaining -lt 0) { 'SlotDeficit' } else { 'SlotsCoverCurrentJobs' }
    $end = ConvertTo-SHIRUtcDate $Report.EndUtc
    $byDay = @{}
    foreach ($day in @($Report) + @($History)) {
        if (!$day -or $day.Hours -ne 24 -or $day.Target -ne $Report.Target -or $day.Runtime -ne $Report.Runtime) { continue }
        # Keep legacy windows without profiles comparable only to other unprofiled windows.
        if (!(Test-SHIRComparisonProfile $day.ComparisonProfile $Report.ComparisonProfile)) { continue }
        $cutoff = ConvertTo-SHIRUtcDate $day.EndUtc
        if (!$end -or !$cutoff) { continue }
        $age = ($end - $cutoff).TotalDays
        if ($age -lt 0 -or $age -gt $Days -or $age -ne [math]::Floor($age)) { continue }
        if ($byDay.ContainsKey($age)) { throw 'Duplicate planning window.' }
        $byDay[$age] = $day
    }
    $valid = @($byDay.Values | Where-Object {
            $_.Complete -eq $true -and !$_.Assessment.Cautions -and !$_.Assessment.Critical -and
            $_.Capacity.State -in 'SustainedPressure', 'NoSustainedPressure'
        })
    $pressure = @($valid | Where-Object { $_.Capacity.State -eq 'SustainedPressure' }).Count
    $state = if ($valid.Count -ne $Days + 1) { 'InsufficientEvidence' }
    elseif ($pressure -gt 1) { 'RecurringPressure' } elseif ($pressure) { 'IsolatedPressure' } else { 'NoObservedPressure' }
    [pscustomobject]@{
        State                 = $state
        RequiredWindows       = $Days + 1
        VerifiedWindows       = $valid.Count
        PressureDays          = $pressure
        Resilience            = $resilience
        SlotsAfterLargestLoss = $remaining
        EstimatedMonthlyCost  = $cost
    }
}

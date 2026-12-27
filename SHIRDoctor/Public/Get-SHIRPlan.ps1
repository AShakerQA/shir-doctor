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
    $inventory = Get-SHIRNodeInventory $Report
    $remaining = $null
    # Only online limits survive, but work on every registered node needs a slot.
    if ($inventory.Exact -gt 0 -and !@($Report.Nodes | Where-Object { !(Test-SHIRJobSnapshot $_) -or $_.Jobs -gt $_.Limit }).Count) {
        $limits = $inventory.Online | Measure-Object Limit -Sum -Maximum
        $remaining = $limits.Sum - $limits.Maximum - ($Report.Nodes | Measure-Object Jobs -Sum).Sum
    }
    $resilience = if ($null -eq $inventory.Exact) { 'Unknown' } elseif (!$inventory.Exact) { 'NoOnlineNodes' } elseif ($inventory.Exact -eq 1) { 'SingleNode' }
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
    $valid = @(foreach ($day in $byDay.Values) {
            if ($day.Complete -isnot [bool] -or !$day.Complete -or $day.Assessment.Cautions -or $day.Assessment.Critical -or
                $day.Capacity.State -notin 'SustainedPressure', 'NoSustainedPressure') { continue }
            # Full daily snapshots must support the stored state with matching measurements.
            if ($day.Schema -eq 2) {
                if (!$day.Requested.Capacity -or $day.Capacity.SustainedMinutes -ne $Report.Capacity.SustainedMinutes) { continue }
                $verified = $true
                foreach ($name in 'QueueLength','CpuPercentage','AvailableMemory') {
                    $rows = @($day.Assessment.Summary | Where-Object Name -EQ $name)
                    if ($rows.Count -ne 1 -or !(Test-SHIRHistoryMinute $day $rows[0])) { $verified = $false; break }
                }
                if (!$verified) { continue }
                try { $limits = Get-SHIRGateLimit $day } catch { continue }
                if (!(Test-SHIRBriefCapacity $day $limits.CpuPercentage)) { continue }
            }
            $day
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

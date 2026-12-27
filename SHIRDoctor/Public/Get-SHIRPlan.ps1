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
    $slots = Get-SHIRSlotSummary $Report
    $byDay = Get-SHIRComparisonIndex $Report $History $Days -IncludeToday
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
                if (!(Test-SHIRPressureEvidence $day $limits.CpuPercentage)) { continue }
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
        Resilience            = $slots.Resilience
        SlotsAfterLargestLoss = $slots.SlotsAfterLargestLoss
        EstimatedMonthlyCost  = $cost
    }
}

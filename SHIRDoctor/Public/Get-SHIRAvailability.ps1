function Get-SHIRAvailability {
    <#
    .SYNOPSIS
    Count observed minute averages with one or more nodes and contiguous zero-node intervals.
    .EXAMPLE
    Get-SHIRAvailability -Metrics $metrics -EndUtc $end -LookbackHours 24
    #>
    param(
        [array]$Metrics,
        [datetime]$EndUtc = [datetime]::UtcNow,
        [ValidateRange(1, 168)][int]$LookbackHours = 24
    )
    $end = Get-SHIRMinute $EndUtc
    $start = $end.AddHours(-$LookbackHours)
    $points = @($Metrics | Where-Object Name -EQ AvailableNodeNumber | ForEach-Object { $_.Points })
    $series = Get-SHIRValidatedSeries AvailableNodeNumber $points $start $end
    $periods = [Collections.Generic.List[object]]::new()
    $online = $mixed = $zero = $longest = 0
    $current = $null
    foreach ($minute in $series.Minutes.Keys | Sort-Object) {
        $count = $series.Minutes[$minute]
        if ($count -ge 1) { $online++; continue }
        if ($count -gt 0) { $mixed++; continue }
        $zero++
        if (!$current -or $current.EndUtc -ne $minute) {
            $current = [pscustomobject]@{StartUtc = $minute; EndUtc = $minute; Minutes = 0 }
            $periods.Add($current)
        }
        $current.Minutes++
        $current.EndUtc = $minute.AddMinutes(1)
        $longest = [math]::Max($longest, $current.Minutes)
    }
    [pscustomobject]@{
        ObservedPercent    = $(if ($online + $zero) { [math]::Round(100 * $online / ($online + $zero), 4) })
        OnlineMinutes      = $online
        ZeroMinutes        = $zero
        MixedMinutes       = $mixed
        UnobservedMinutes  = 60 * $LookbackHours - $series.Minutes.Count
        Interruptions      = $periods.Count
        LongestZeroMinutes = $longest
        Periods            = $periods.ToArray()
    }
}

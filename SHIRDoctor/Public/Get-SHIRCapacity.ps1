function Get-SHIRCapacity {
    <#
    .SYNOPSIS
    Find consecutive queued minutes under pressure and current slot headroom.
    .EXAMPLE
    Get-SHIRCapacity -Report $report -Metrics $metrics
    #>
    param(
        [Parameter(Mandatory)]$Report,
        [array]$Metrics,
        [ValidateRange(1, 100)][int]$CPUWarning = 85,
        [ValidateRange(1, 1099511627776)][long]$MemoryFloor = 1GB,
        [ValidateRange(1, 1440)][int]$SustainedMinutes = 5
    )
    $end = Get-SHIRMinute $Report.EndUtc
    $start = $end.AddHours(-$Report.Hours)
    $inventory = Test-SHIRNodeInventory $Report
    $online = @(if ($inventory) { $Report.Nodes | Where-Object { Test-SHIROnlineStatus $_.Status } })
    $slots = 0
    $known = $online.Count -gt 0
    foreach ($node in $online) {
        if (!$node.Limit -or $null -eq $node.Jobs -or $node.Jobs -lt 0 -or $node.Jobs -gt $node.Limit) { $known = $false }
        else { $slots += $node.Limit - $node.Jobs }
    }
    $signals = @{}
    $trusted = $true
    foreach ($key in 'CpuPercentage', 'AvailableMemory', 'QueueLength') {
        $points = @($Metrics | Where-Object Name -EQ $key | ForEach-Object { $_.Points })
        $series = Get-SHIRValidatedSeries $key $points $start $end
        if ($series.Invalid -or $series.Minutes.Count -lt (Get-SHIRMinimumSampleCount $Report.Hours)) { $trusted = $false }
        $signals[$key] = $series.Minutes
    }
    $cpu = $signals.CpuPercentage.Values | Measure-Object -Minimum -Maximum
    if ($cpu.Count -ge 60 -and $cpu.Minimum -eq $cpu.Maximum) { $trusted = $false }
    $recommendations = @()
    if ($online.Count -eq 1) { $recommendations += 'Review single-node dependency and failover requirements.' }
    if ($known -and $slots -eq 0) { $recommendations += 'All online job slots are occupied at collection time.' }
    $pressure = foreach ($key in 'CpuPercentage', 'AvailableMemory') {
        $run = 0
        $longest = 0
        $previous = $null
        $matched = 0
        foreach ($minute in $signals.QueueLength.Keys | Sort-Object) {
            if (!$signals[$key].ContainsKey($minute)) { continue }
            $matched++
            $value = $signals[$key][$minute]
            $high = if ($key -eq 'CpuPercentage') { $value -ge $CPUWarning } else { $value -lt $MemoryFloor }
            if ($signals.QueueLength[$minute] -gt 0 -and $high) {
                $run = if ($previous -and $minute -eq $previous.AddMinutes(1)) { $run + 1 } else { 1 }
                $longest = [math]::Max($longest, $run)
            }
            else { $run = 0 }
            $previous = $minute
        }
        if ($matched -lt (Get-SHIRMinimumSampleCount $Report.Hours)) { $trusted = $false }
        [pscustomobject]@{
            Metric                       = $key
            MatchedMinutes               = $matched
            LongestQueuedPressureMinutes = $longest
        }
    }
    $state = if (!$trusted) {
        $recommendations += 'Verify missing, invalid or flat telemetry before sizing.'
        'Unknown'
    }
    elseif ($pressure.LongestQueuedPressureMinutes -ge $SustainedMinutes) {
        $recommendations += 'Review overlapping workloads and capacity during sustained queued pressure.'
        'SustainedPressure'
    }
    else { 'NoSustainedPressure' }
    [pscustomobject]@{
        State            = $state
        OnlineNodes      = $(if ($inventory) { $online.Count })
        AvailableSlots   = $(if ($known) { $slots })
        SustainedMinutes = $SustainedMinutes
        Pressure         = $pressure
        Recommendations  = $recommendations
    }
}

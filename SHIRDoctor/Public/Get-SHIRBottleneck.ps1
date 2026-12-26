function Get-SHIRBottleneck {
    <#
    .SYNOPSIS
    Count intervals of resource pressure while work is queued.
    .EXAMPLE
    Get-SHIRBottleneck -Metrics $metrics -Nodes $nodes
    #>
    param(
        [array]$Metrics,
        [array]$Nodes,
        [ValidateRange(1, 100)][int]$CPUWarning = 85,
        [ValidateRange(1, 1099511627776)][long]$MemoryFloor = 1GB
    )
    $samples = @{}
    foreach ($name in 'CpuPercentage', 'AvailableMemory', 'QueueLength') {
        $points = @($Metrics | Where-Object Name -EQ $name | ForEach-Object { $_.Points })
        $series = Get-SHIRValidatedSeries $name $points
        foreach ($key in $series.Minutes.Keys) {
            if (!$samples.ContainsKey($key)) { $samples[$key] = @{} }
            $samples[$key][$name] = $series.Minutes[$key]
        }
    }
    foreach ($signal in 'CpuPercentage', 'AvailableMemory') {
        $matched = 0
        $pressure = 0
        foreach ($row in $samples.Values) {
            if (!$row.ContainsKey($signal) -or !$row.ContainsKey('QueueLength')) { continue }
            $matched++
            if ($row.QueueLength -le 0) { continue }
            if (($signal -eq 'CpuPercentage' -and $row[$signal] -ge $CPUWarning) -or
                ($signal -eq 'AvailableMemory' -and $row[$signal] -lt $MemoryFloor)) { $pressure++ }
        }
        $state = if (!$matched) { 'Unknown' } elseif ($pressure) { 'Pressure' } else { 'NoOverlap' }
        [pscustomobject]@{
            Signal    = $signal
            State     = $state
            Matched   = $matched
            Intervals = $pressure
        }
    }
    foreach ($node in $Nodes) {
        $state = if (!$node.Limit -or $null -eq $node.Jobs) { 'Unknown' }
        elseif ($node.Jobs -ge $node.Limit) { 'Full' } else { 'Available' }
        [pscustomobject]@{
            Signal = 'CurrentConcurrency'
            Node   = $node.Name
            State  = $state
            Jobs   = $node.Jobs
            Limit  = $node.Limit
        }
    }
}

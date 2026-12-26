function Get-SHIRCopyWindow {
    <#
    .SYNOPSIS
    Compare activity windows with paired VM minute averages.
    .EXAMPLE
    Get-SHIRCopyWindow $pipeline.Copies $cache
    #>
    param(
        [array]$Copies,
        [hashtable]$MinuteCache,
        [ValidateRange(1, 100)][int]$CPUWarning = 85,
        [ValidateRange(1, 1048576)][long]$MemoryFloorMB = 1024
    )
    $cpu = $MinuteCache['Percentage CPU'] ?? @{}
    $memory = $MinuteCache['Available Memory Bytes'] ?? @{}
    $valid = @{}
    foreach ($copy in $Copies) {
        $signal = 'Unknown'
        $matched = 0
        $peak = $minMB = $minutes = $null
        $start = ConvertTo-SHIRUtcDate $copy.StartUtc
        $stop = ConvertTo-SHIRUtcDate $copy.EndUtc
        if ($null -ne $start -and $null -ne $stop) {
            $first = Get-SHIRMinute $start
            if ($stop -gt $start -and ($stop - $first).TotalHours -le 168) {
                $minutes = [math]::Ceiling(($stop - $first).TotalMinutes)
                for ($offset = 0; $offset -lt $minutes; $offset++) {
                    $time = $first.AddMinutes($offset)
                    if (!$cpu.ContainsKey($time) -or !$memory.ContainsKey($time)) { continue }
                    # Validate each paired minute once even when copies overlap.
                    if (!$valid.ContainsKey($time)) {
                        $valid[$time] = (Test-SHIRMeasurement $cpu[$time]) -and $cpu[$time] -le 100 -and
                            (Test-SHIRMeasurement $memory[$time])
                    }
                    if (!$valid[$time]) { continue }
                    $matched++
                    if ($cpu[$time] -gt $peak) { $peak = $cpu[$time] }
                    $mb = $memory[$time] / 1MB
                    if ($null -eq $minMB -or $mb -lt $minMB) { $minMB = $mb }
                }
                if ($matched -eq $minutes) {
                    $signal = if ($peak -ge $CPUWarning -and $minMB -lt $MemoryFloorMB) { 'CPUAndMemory' }
                    elseif ($peak -ge $CPUWarning) { 'HighCPU' }
                    elseif ($minMB -lt $MemoryFloorMB) { 'LowMemory' } else { 'NoThresholdCrossed' }
                }
            }
        }
        [pscustomobject]@{
            Pipeline     = $copy.Pipeline
            RunId        = $copy.RunId
            Activity     = $copy.Activity
            StartUtc     = $start
            EndUtc       = $stop
            Minutes      = $minutes
            Matched      = $matched
            PeakCPU      = $peak
            MinimumMB    = $minMB
            Signal       = $signal
            QueueSeconds = $copy.QueueSeconds
            KBps         = $copy.KBps
        }
    }
}

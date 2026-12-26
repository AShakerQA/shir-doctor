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
    foreach ($copy in $Copies) {
        $signal = 'Unknown'
        $matched = 0
        $peak = $minMB = $minutes = $null
        if ($copy.StartUtc -and $copy.EndUtc) {
            $start = ([datetimeoffset]$copy.StartUtc).UtcDateTime
            $stop = ([datetimeoffset]$copy.EndUtc).UtcDateTime
            $first = Get-SHIRMinute $start
            if ($stop -gt $start -and ($stop - $first).TotalHours -le 168) {
                $minutes = [math]::Ceiling(($stop - $first).TotalMinutes)
                for ($time = $first; $time -lt $stop; $time = $time.AddMinutes(1)) {
                    if (!$cpu.ContainsKey($time) -or !$memory.ContainsKey($time)) { continue }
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

function Get-SHIRPipelineBreakdown {
    <#
    .SYNOPSIS
    Measure wall time covered by observed activities for one factory run.
    .EXAMPLE
    Get-SHIRPipelineBreakdown -Run $run -Activities $activities
    #>
    param([Parameter(Mandatory)]$Run, [array]$Activities)
    $valid = $Run.RunStart -and $Run.RunEnd
    $intervals = @(foreach ($item in $Activities) {
            if (!$item.ActivityRunStart -or !$item.ActivityRunEnd) { continue }
            $start = [datetimeoffset]$item.ActivityRunStart
            $end = [datetimeoffset]$item.ActivityRunEnd
            if ($end -lt $start) { continue }
            [pscustomobject]@{
                Name     = $item.ActivityName
                Type     = $item.ActivityType
                Status   = $item.Status
                StartUtc = $start.UtcDateTime
                EndUtc   = $end.UtcDateTime
                Seconds  = ($end - $start).TotalSeconds
            }
        })
    $covered = 0.0
    $unobserved = $null
    if ($valid) {
        $cursor = ([datetimeoffset]$Run.RunStart).UtcDateTime
        $stop = ([datetimeoffset]$Run.RunEnd).UtcDateTime
        $total = ($stop - $cursor).TotalSeconds
        foreach ($span in $intervals | Sort-Object StartUtc) {
            $left = if ($cursor -gt $span.StartUtc) { $cursor } else { $span.StartUtc }
            $right = if ($stop -lt $span.EndUtc) { $stop } else { $span.EndUtc }
            if ($right -gt $left) {
                $covered += ($right - $left).TotalSeconds
                $cursor = $right
            }
        }
        if ($total -ge 0) { $unobserved = [math]::Max(0.0, ($total - $covered)) }
    }
    [pscustomobject]@{
        Pipeline          = $Run.PipelineName
        RunId             = $Run.RunId
        Intervals         = $intervals
        Activities        = $Activities.Count
        Untimed           = $Activities.Count - $intervals.Count
        CoveredSeconds    = $(if ($null -ne $unobserved) { $covered })
        UnobservedSeconds = $unobserved
        Longest           = ($intervals | Sort-Object Seconds -Descending | Select-Object -First 1)
    }
}

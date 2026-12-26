function Get-SHIRPipelineBreakdown {
    <#
    .SYNOPSIS
    Measure wall time covered by observed activities for one factory run.
    .EXAMPLE
    Get-SHIRPipelineBreakdown -Run $run -Activities $activities
    #>
    param([Parameter(Mandatory)]$Run, [array]$Activities)
    $cursor = ConvertTo-SHIRUtcDate $Run.RunStart
    $stop = ConvertTo-SHIRUtcDate $Run.RunEnd
    $intervals = @(foreach ($item in $Activities) {
            $start = ConvertTo-SHIRUtcDate $item.ActivityRunStart
            $end = ConvertTo-SHIRUtcDate $item.ActivityRunEnd
            if ($null -eq $start -or $null -eq $end -or $end -lt $start) { continue }
            [pscustomobject]@{
                Name     = $item.ActivityName
                Type     = $item.ActivityType
                Status   = $item.Status
                StartUtc = $start
                EndUtc   = $end
                Seconds  = ($end - $start).TotalSeconds
            }
        })
    $covered = 0.0
    $unobserved = $null
    if ($null -ne $cursor -and $null -ne $stop) {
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

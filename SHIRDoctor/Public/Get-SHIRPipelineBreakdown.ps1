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
    $coverage = Measure-SHIRRunCoverage $intervals $cursor $stop
    [pscustomobject]@{
        Pipeline          = $Run.PipelineName
        RunId             = $Run.RunId
        Intervals         = $intervals
        Activities        = $Activities.Count
        Untimed           = $Activities.Count - $intervals.Count
        CoveredSeconds    = $coverage.CoveredSeconds
        UnobservedSeconds = $coverage.UnobservedSeconds
        Longest           = ($intervals | Sort-Object Seconds -Descending | Select-Object -First 1)
    }
}

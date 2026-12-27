function Export-SHIREvidence {
    <#
    .SYNOPSIS
    Export aggregate evidence with optional before/after deployment windows.
    .EXAMPLE
    Export-SHIREvidence $report $metrics ./incident.json -DeploymentUtc $dates
    #>
    param(
        [Parameter(Mandatory)]$Report,
        [array]$Metrics,
        [Parameter(Mandatory)][string]$Path,
        [object[]]$DeploymentUtc,
        [int]$CPUWarning = 85,
        [long]$MemoryFloor = 1GB
    )
    $signals = @(Get-SHIRBottleneck -Metrics $Metrics -Nodes $Report.Nodes -CPUWarning $CPUWarning -MemoryFloor $MemoryFloor)
    $windows = foreach ($date in $DeploymentUtc) {
        $instant = ConvertTo-SHIRUtcBoundary $date
        $minute = Get-SHIRMinute $instant
        foreach ($series in $Metrics) {
            if ($series.Name -notin 'CpuPercentage', 'QueueLength', 'AverageTaskPickupDelay') { continue }
            $before = @()
            $after = @()
            $valid = Get-SHIRValidatedSeries $series.Name $series.Points
            foreach ($bucket in $valid.Minutes.Keys) {
                $delta = ($bucket - $minute).TotalMinutes
                if ($delta -ge -30 -and $delta -lt 0) { $before += $valid.Minutes[$bucket] }
                if ($delta -ge 0 -and $delta -lt 30) { $after += $valid.Minutes[$bucket] }
            }
            [pscustomobject]@{
                Deployment  = $instant
                Metric      = $series.Name
                BeforeMean  = ($before | Measure-Object -Average).Average
                BeforeCount = $before.Count
                AfterMean   = ($after | Measure-Object -Average).Average
                AfterCount  = $after.Count
            }
        }
    }
    $complete = $Report.Nodes -and (Test-SHIRNodeIdentity $Report.Nodes -RequireNames:([bool]$Report.Schema)) -and
        !@($Report.Nodes | Where-Object { !(Test-SHIRJobSnapshot $_) }).Count
    $bundle = [ordered]@{
        Schema        = 1
        EndUtc        = ConvertTo-SHIRUtcDate $Report.EndUtc
        Hours         = [int]$Report.Hours
        MissingCount  = @($Report.Gaps ?? $Report.Assessment.Missing ?? @()).Count
        Findings      = @($signals | Select-Object Signal, State, Matched, Intervals)
        JobSlotsInUse = $(if ($complete) { ($Report.Nodes | Measure-Object Jobs -Sum).Sum })
        KnownLimits   = $(if ($complete) { ($Report.Nodes | Measure-Object Limit -Sum).Sum })
        Windows       = @($windows)
    }
    Write-SHIRPrivateFile $Path ($bundle | ConvertTo-Json -Depth 8)
}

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
        [datetimeoffset[]]$DeploymentUtc,
        [int]$CPUWarning = 85,
        [long]$MemoryFloor = 1GB
    )
    $signals = @(Get-SHIRBottleneck -Metrics $Metrics -Nodes $Report.Nodes -CPUWarning $CPUWarning -MemoryFloor $MemoryFloor)
    $windows = foreach ($date in $DeploymentUtc) {
        foreach ($series in $Metrics) {
            if ($series.Name -notin 'CpuPercentage', 'QueueLength', 'AverageTaskPickupDelay') { continue }
            $before = @()
            $after = @()
            $valid = Get-SHIRValidatedSeries $series.Name $series.Points
            foreach ($bucket in $valid.Minutes.Keys) {
                $p = @{TimeStamp = $bucket; Average = $valid.Minutes[$bucket] }
                if (!$p.TimeStamp -or $null -eq $p.Average) { continue }
                $delta = (([datetimeoffset]$p.TimeStamp) - (Get-SHIRMinute $date)).TotalMinutes
                if ($delta -ge -30 -and $delta -lt 0) { $before += [double]$p.Average }
                if ($delta -ge 0 -and $delta -lt 30) { $after += [double]$p.Average }
            }
            [pscustomobject]@{
                Deployment  = $date.UtcDateTime
                Metric      = $series.Name
                BeforeMean  = ($before | Measure-Object -Average).Average
                BeforeCount = $before.Count
                AfterMean   = ($after | Measure-Object -Average).Average
                AfterCount  = $after.Count
            }
        }
    }
    $complete = $Report.Nodes -and !@($Report.Nodes | Where-Object { !$_.Limit -or $null -eq $_.Jobs }).Count
    $bundle = [ordered]@{
        Schema        = 1
        EndUtc        = [datetime]$Report.EndUtc
        Hours         = [int]$Report.Hours
        MissingCount  = @($Report.Gaps ?? $Report.Assessment.Missing ?? @()).Count
        Findings      = @($signals | Select-Object Signal, State, Matched, Intervals)
        JobSlotsInUse = $(if ($complete) { ($Report.Nodes | Measure-Object Jobs -Sum).Sum })
        KnownLimits   = $(if ($complete) { ($Report.Nodes | Measure-Object Limit -Sum).Sum })
        Windows       = @($windows)
    }
    Assert-SHIRLocalPath $Path
    $bundle | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $Path -ErrorAction Stop
}

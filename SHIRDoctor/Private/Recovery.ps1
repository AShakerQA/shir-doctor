function Get-SHIRRecovery($Pipeline) {
    $known = @($Pipeline.ObservedRuns | Where-Object { $_.GroupId -and $_.RunId })
    $groups = @(foreach ($group in $known | Group-Object Pipeline, GroupId) {
            if ($group.Count -lt 2) { continue }
            $ordered = @($group.Group | Sort-Object { if ($_.Start) { ([datetimeoffset]$_.Start).UtcDateTime } })
            $latest = $ordered[-1]
            $earlier = @($ordered[0..($ordered.Count - 2)] | Where-Object Status -EQ Failed)
            $state = 'Unknown'
            $elapsed = $null
            if ($latest.IsLatest -is [bool] -and $latest.IsLatest -and $latest.End -and $earlier.Count -and
                !@($ordered | Where-Object { !$_.Start }).Count -and
                @($ordered.RunId | Sort-Object -Unique).Count -eq $ordered.Count -and
                ([datetimeoffset]$latest.Start) -gt ([datetimeoffset]$ordered[-2].Start)) {
                $seconds = (([datetimeoffset]$latest.End) - ([datetimeoffset]$ordered[0].Start)).TotalSeconds
                if ($seconds -ge 0) {
                    $elapsed = $seconds
                    if ($latest.Status -eq 'Succeeded') { $state = 'Recovered' }
                    elseif ($latest.Status -eq 'Failed') { $state = 'StillFailed' }
                }
            }
            [pscustomobject]@{
                Pipeline     = $latest.Pipeline
                LastRun      = $latest.RunId
                ObservedRuns = $ordered.Count
                State        = $state
                SpanSeconds  = $elapsed
            }
        })
    $attempts = @(foreach ($item in $Pipeline.Copies) {
            $number = 0
            if ([int]::TryParse([string]$item.RetryAttempt, [ref]$number) -and $number -ge 0) {
                [pscustomobject]@{
                    Pipeline    = $item.Pipeline
                    Activity    = $item.Activity
                    RunId       = $item.RunId
                    RetryNumber = $number
                    Status      = $item.Status
                    Bytes       = $item.Bytes
                }
            }
        })
    [pscustomobject]@{
        Groups               = $groups
        RunsWithoutGroup     = $Pipeline.FactoryRuns - $known.Count
        Recovered            = @($groups | Where-Object State -EQ Recovered).Count
        CopiesWithoutAttempt = $Pipeline.Copies.Count - $attempts.Count
        RetryObservations    = @($attempts | Where-Object RetryNumber -GT 0)
        InitialObservations  = @($attempts | Where-Object RetryNumber -EQ 0).Count
    }
}

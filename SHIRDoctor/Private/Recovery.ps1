function Get-SHIRRecovery($Pipeline) {
    $known = @($Pipeline.ObservedRuns | Where-Object { $_.GroupId -and $_.RunId })
    $groups = @(foreach ($group in $known | Group-Object Pipeline, GroupId) {
            if ($group.Count -lt 2) { continue }
            $valid = $true
            $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            $ordered = @(foreach ($run in $group.Group) {
                    $begin = ConvertTo-SHIRUtcDate $run.Start
                    $finish = ConvertTo-SHIRUtcDate $run.End
                    if (!$begin -or !$finish -or $finish -lt $begin -or !$ids.Add([string]$run.RunId) -or
                        ($null -ne $run.IsLatest -and $run.IsLatest -isnot [bool])) { $valid = $false }
                    [pscustomobject]@{Run=$run; Start=$begin; End=$finish}
                }) | Sort-Object Start
            $latest = $ordered[-1].Run
            $earlierFailure = $false
            for ($i=0; $i -lt $ordered.Count - 1; $i++) {
                $item = $ordered[$i]
                if ($item.Run.IsLatest -or $item.Start -ge $ordered[$i+1].Start -or $item.End -gt $ordered[$i+1].Start) {
                    $valid = $false
                }
                if ($item.Run.Status -eq 'Failed') { $earlierFailure = $true }
            }
            $state = 'Unknown'
            $elapsed = $null
            if ($valid -and $latest.IsLatest -and $earlierFailure -and $latest.Status -in 'Succeeded','Failed') {
                $elapsed = ($ordered[-1].End - $ordered[0].Start).TotalSeconds
                $state = if ($latest.Status -eq 'Succeeded') { 'Recovered' } else { 'StillFailed' }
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

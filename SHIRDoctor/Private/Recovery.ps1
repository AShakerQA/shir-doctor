function Get-SHIRRecovery($Pipeline) {
    # Keep the two identity components separate, with no culture-dependent
    # comparison, delimiter collisions or implicit conversion of collections.
    $pipelines = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    $buckets = [Collections.Generic.List[object]]::new()
    $known = 0
    foreach ($run in $Pipeline.ObservedRuns) {
        $id = $run.GroupId
        if (($id -isnot [string] -and $id -isnot [guid]) -or [string]::IsNullOrWhiteSpace($id) -or
            [string]$id -match '[\p{Cc}\p{Cf}]' -or $null -eq $run.RunId -or
            $run.RunId.GetType() -notin [string], [guid], [int], [long] -or
            [string]$run.RunId -cnotmatch '\A[A-Za-z0-9_-]{1,128}\z') { continue }
        $name = [string]$run.Pipeline
        if (!$pipelines.ContainsKey($name)) { $pipelines[$name] = [hashtable]::new([StringComparer]::OrdinalIgnoreCase) }
        $byGroup = $pipelines[$name]
        if (!$byGroup.ContainsKey([string]$id)) {
            $byGroup[[string]$id] = [Collections.Generic.List[object]]::new()
            $buckets.Add($byGroup[[string]$id])
        }
        $byGroup[[string]$id].Add($run)
        $known++
    }
    $groups = @(foreach ($group in $buckets) {
            if ($group.Count -lt 2) { continue }
            $valid = $true
            $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            $ordered = @(foreach ($run in $group) {
                    $begin = ConvertTo-SHIRUtcDate $run.Start
                    $finish = ConvertTo-SHIRUtcDate $run.End
                    if ($run.Pipeline -isnot [string] -or !$run.Pipeline.Trim() -or $run.Pipeline -match '[\p{Cc}\p{Cf}]' -or
                        $run.Status -isnot [string] -or [array]::IndexOf($script:shirRunStates, $run.Status) -lt 0 -or
                        !$begin -or !$finish -or $finish -lt $begin -or !$ids.Add([string]$run.RunId) -or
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
        RunsWithoutGroup     = ($Pipeline.FactoryRuns ?? $Pipeline.ObservedRuns.Count) - $known
        Recovered            = @($groups | Where-Object State -EQ Recovered).Count
        CopiesWithoutAttempt = $Pipeline.Copies.Count - $attempts.Count
        RetryObservations    = @($attempts | Where-Object RetryNumber -GT 0)
        InitialObservations  = @($attempts | Where-Object RetryNumber -EQ 0).Count
    }
}

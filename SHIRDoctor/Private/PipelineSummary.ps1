# Ordinal lookups keep status validation cheap even for a full 50,000-run window.
$script:shirRunStates = [string[]]@('Succeeded','Failed','Cancelled','Canceling','Cancelling','InProgress','Queued','Pending')
$script:shirCopyStates = $script:shirRunStates + @('Skipped','Waiting','Retrying')

function Get-SHIRActivityKey($RunId, $Activity) {
    # No provider ID means we cannot tell two loop iterations from a replay.
    $id = $Activity.ActivityRunId
    if ($null -eq $id) { return }
    $attempt = $Activity.RetryAttempt ?? 0
    if (($id -isnot [string] -and $id -isnot [guid]) -or [string]$id -cnotmatch '\A[A-Za-z0-9_-]{1,128}\z' -or
        $attempt.GetType() -notin [string],[int],[long] -or [string]$attempt -cnotmatch '\A[0-9]{1,9}\z') {
        throw [IO.InvalidDataException]::new('Invalid activity identity.')
    }
    "$RunId/$id/$([int]$attempt)"
}

function Test-SHIRCopyEvidence($Copy, $Parent, $Seen, [switch]$WithoutParent) {
    # Copy intervals may extend beyond the factory update window.
    $start = $Copy.StartUtc
    $finish = $Copy.EndUtc
    if ($null -ne $start -and ($start -isnot [datetime] -or $start.Kind -eq 'Local')) {
        $start = ConvertTo-SHIRUtcDate $start
        if (!$start) { return $false }
    }
    if ($null -ne $finish -and ($finish -isnot [datetime] -or $finish.Kind -eq 'Local')) {
        $finish = ConvertTo-SHIRUtcDate $finish
        if (!$finish) { return $false }
    }
    if ($start -and $finish -and $finish -lt $start) { return $false }
    if ($WithoutParent) { return $true }
    if (!$Parent -or ($null -ne $Copy.RunStatus -and ![object]::Equals($Parent.Status, $Copy.RunStatus)) -or
        ($null -ne $Copy.Pipeline -and ![object]::Equals($Parent.Pipeline, $Copy.Pipeline))) { return $false }
    if ($null -eq $Copy.ActivityRunId) { return $true }
    try { return $Seen.Add((Get-SHIRActivityKey $Parent.RunId $Copy)) }
    catch [IO.InvalidDataException] { return $false }
}

function Test-SHIRRunCount($Pipeline, $Counts, [switch]$AllowMissing) {
    $totals = @{
        FactoryRuns = @($Pipeline.ObservedRuns).Count
        FactorySucceeded = [int]$Counts.Succeeded
        FactoryFailures = [int]$Counts.Failed
        FactoryInProgress = [int]$Counts.InProgress
        FactoryCancelled = [int]$Counts.Cancelled
    }
    foreach ($key in $totals.Keys) {
        $value = $Pipeline.$key
        if ($AllowMissing -and $null -eq $value) { continue }
        if (!(Test-SHIRMeasurement $value -Whole) -or $value -ne $totals[$key]) { return $false }
    }
    return $true
}

function Test-SHIRFactoryEvidence($Pipeline, [switch]$CheckCopies, $ReportEnd) {
    if (!$Pipeline -or $Pipeline.InspectionErrors.InvalidRunStatus) { return $false }
    $runs = $Pipeline.ObservedRuns
    $byId = @{}
    if ($null -ne $runs) {
        if ($runs -isnot [array] -or $runs.Count -gt 50000) { return $false }
        $cutoff = ConvertTo-SHIRUtcDate ($Pipeline.WindowEnd ?? $ReportEnd)
        $counts = @{}
        foreach ($run in $runs) {
            if (($run.RunId -isnot [string] -and $run.RunId -isnot [guid]) -or
                [string]$run.RunId -cnotmatch '\A[A-Za-z0-9_-]{1,128}\z' -or $byId.ContainsKey([string]$run.RunId) -or
                $run.Status -isnot [string] -or [array]::IndexOf($script:shirRunStates, $run.Status) -lt 0) { return $false }
            # Keep the UTC fast path inline for reports with up to 50,000 runs.
            $previous = $null
            foreach ($stamp in $run.Start, $run.End) {
                if ($null -eq $stamp) { continue }
                if ($stamp -isnot [datetime] -or $stamp.Kind -eq 'Local') { $stamp = ConvertTo-SHIRUtcDate $stamp }
                if (!$stamp -or ($cutoff -and $stamp -ge $cutoff) -or ($previous -and $stamp -lt $previous)) { return $false }
                $previous = $stamp
            }
            $byId[[string]$run.RunId] = $run
            $counts[$run.Status]++
        }
        if (!(Test-SHIRRunCount $Pipeline $counts)) { return $false }
    }
    if (!$CheckCopies) { return $true }
    # Legacy summaries may omit runs or include only queue measurements.
    $counts = @{}
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $hasTotals = $null -ne $Pipeline.SuccessfulCopies -or $null -ne $Pipeline.FailedCopies
    foreach ($copy in $Pipeline.Copies) {
        if ($null -eq $runs -and ($null -ne $copy.StartUtc -or $null -ne $copy.EndUtc) -and
            !(Test-SHIRCopyEvidence $copy -WithoutParent)) { return $false }
        if ($null -eq $runs -and !$hasTotals -and $null -eq $copy.Status) { continue }
        if ($copy.Status -isnot [string] -or [array]::IndexOf($script:shirCopyStates, $copy.Status) -lt 0) { return $false }
        $counts[$copy.Status]++
        if ($null -eq $runs) { continue }
        if ($copy.RunId -isnot [string] -and $copy.RunId -isnot [guid]) { return $false }
        $parent = $byId[[string]$copy.RunId]
        if (!(Test-SHIRCopyEvidence $copy $parent $seen)) { return $false }
    }
    foreach ($key in 'SuccessfulCopies','FailedCopies') {
        if ($null -eq $Pipeline.$key) { continue }
        $status = if ($key -eq 'SuccessfulCopies') { 'Succeeded' } else { 'Failed' }
        if (!(Test-SHIRMeasurement $Pipeline.$key -Whole) -or $Pipeline.$key -ne [int]$counts[$status]) { return $false }
    }
    return $true
}

function ConvertTo-SHIRCopyObservation {
    param($Activity, $Run, $IntegrationRuntimeName, $ActivityRoles)

    $details = $activity.Output
    if ($null -ne $details -and $details.GetType().FullName -eq 'Newtonsoft.Json.Linq.JObject') {
        $details = $details.ToString()
    }
    if ($details -is [string]) {
        if ($details.Length -gt 1MB) { return @{Incomplete = $true; Copy = $null} }
        try { $details = ConvertFrom-Json $details -Depth 32 -NoEnumerate -ErrorAction Stop }
        catch { return @{Incomplete = $true; Copy = $null} }
    }
    # Accept an exact runtime with an optional region such as ((Europe) UK South).
    # Splitting on the first parenthesis would attribute malformed labels as well.
    $label = $details.effectiveIntegrationRuntime
    if ($details -is [array] -or $label -isnot [string] -or $label -match '[\p{Cc}\p{Cf}]' -or
        $label -cnotmatch '\A(?<runtime>[A-Za-z0-9-]{1,63})(?: \((?=\S)(?:[^()]|\([^()]+\))+(?<!\s)\))?\z') {
        return @{Incomplete = $true; Copy = $null}
    }
    if (!$Matches.runtime.Equals($IntegrationRuntimeName, [StringComparison]::OrdinalIgnoreCase)) {
        return @{Incomplete = $false; Copy = $null}
    }
    $status = $activity.Status
    $invalid = $status -isnot [string] -or [array]::IndexOf($script:shirCopyStates, $status) -lt 0
    if ($invalid) { $status = $null }
    $startUtc = ConvertTo-SHIRUtcDate $activity.ActivityRunStart
    $endUtc = ConvertTo-SHIRUtcDate $activity.ActivityRunEnd
    if (($null -ne $activity.ActivityRunStart -and !$startUtc) -or ($null -ne $activity.ActivityRunEnd -and !$endUtc) -or
        ($startUtc -and $endUtc -and $endUtc -lt $startUtc)) { $invalid = $true }
    $values = @{
        BytesRead    = $details.dataRead
        FilesRead    = $details.filesRead
        FilesWritten = $details.filesWritten
        KBps         = $details.throughput
        Bytes        = $details.dataWritten
        Seconds      = $details.copyDuration
        QueueSeconds = $details.durationInQueue.integrationRuntimeQueue
    }
    if ($details.durationInQueue -is [array]) { $values.QueueSeconds = $null; $invalid = $true }
    foreach ($field in @($values.Keys)) {
        $whole = $field -in 'Bytes', 'BytesRead', 'FilesRead', 'FilesWritten'
        if ($null -ne $values[$field] -and !(Test-SHIRMeasurement $values[$field] -Whole:$whole)) {
            $values[$field] = $null
            $invalid = $true
        }
    }
    $roleKey = "$($run.PipelineName)/$($activity.ActivityName)"
    $failureType = [string]$activity.Error.failureType
    if ($failureType -notin 'UserError', 'SystemError', 'BadGateway', 'AzureDataFactoryIssue') {
        $failureType = $null
    }
    $copy = [pscustomobject]($values + @{
            ActivityRunId = $activity.ActivityRunId
            RetryAttempt = $(if ([string]$activity.RetryAttempt -match '\A[0-9]{1,9}\z') { [int]$activity.RetryAttempt })
            StartUtc     = $startUtc
            EndUtc       = $endUtc
            RunStatus    = $run.Status
            Activity     = $activity.ActivityName
            RunId        = $run.RunId
            Role         = $ActivityRoles[$roleKey] ?? $ActivityRoles[[string]$activity.ActivityName] ?? 'Unclassified'
            Pipeline     = $run.PipelineName
            Status       = $status
            FailureType  = $failureType
        })
    @{Incomplete = $invalid; Copy = $copy}
}

function Test-SHIRActivityReplay($First, $Next) {
    # Compare the fields used by the breakdown, diagnostics and copy statistics.
    # Comparing raw provider JSON would make object property order significant.
    foreach ($field in 'ActivityType','ActivityName','Status') {
        if (![object]::Equals($First.Row.$field, $Next.Row.$field)) { return $false }
    }
    foreach ($field in 'ActivityRunStart','ActivityRunEnd') {
        if ((ConvertTo-SHIRUtcDate $First.Row.$field) -ne (ConvertTo-SHIRUtcDate $Next.Row.$field)) { return $false }
    }
    if ($First.Row.Status -eq 'Failed' -and
        (Get-SHIRFailureHint $First.Row.Error).Category -ne (Get-SHIRFailureHint $Next.Row.Error).Category) { return $false }
    if ($First.Result.Incomplete -ne $Next.Result.Incomplete -or [bool]$First.Result.Copy -ne [bool]$Next.Result.Copy) { return $false }
    foreach ($field in 'BytesRead','FilesRead','FilesWritten','KBps','Bytes','Seconds','QueueSeconds','FailureType') {
        if (![object]::Equals($First.Result.Copy.$field, $Next.Result.Copy.$field)) { return $false }
    }
    return $true
}

function Get-SHIRPipelineSummary {
    param($Runs, $Scope, $Start, $End, $MaxRuns, $Context, $IntegrationRuntimeName, $ActivityRoles)
    $ErrorActionPreference = 'Stop'
    $breakdowns = [Collections.Generic.List[object]]::new()
    $failures = 0
    $codes = @{}
    $issues = [Collections.Generic.List[object]]::new()
    $lastSuccess = @{}
    # Reconcile provider retries before applying the inspection budget. A conflicting
    # run invalidates factory counts, so let the daily collector record a pipeline gap.
    $byId = @{}
    $runs = @(foreach ($item in $runs) {
            if (($item.RunId -isnot [string] -and $item.RunId -isnot [guid]) -or
                [string]$item.RunId -cnotmatch '\A[A-Za-z0-9_-]{1,128}\z') { throw [IO.InvalidDataException]::new('Invalid pipeline run ID.') }
            $id = [string]$item.RunId
            $status = $item.Status
            if ($status -isnot [string] -or [array]::IndexOf($script:shirRunStates, $status) -lt 0) {
                $status = $null
                $codes['InvalidRunStatus']++
            }
            $begin = if ($null -ne $item.RunStart) { ConvertTo-SHIRUtcDate $item.RunStart }
            $finish = if ($null -ne $item.RunEnd) { ConvertTo-SHIRUtcDate $item.RunEnd }
            $updated = $item.LastUpdated
            if ($null -ne $updated) {
                $updated = ConvertTo-SHIRUtcDate $updated
                if (!$updated -or $updated -lt $Start -or $updated -ge $End) {
                    throw [IO.InvalidDataException]::new('Invalid factory update window.')
                }
            }
            # Earlier work may be updated in this window, but a later start or
            # completion cannot be evidence for a window that already closed.
            if ($begin -ge $End -or $finish -ge $End) {
                throw [IO.InvalidDataException]::new('Run exceeds the factory update window.')
            }
            if (($null -ne $item.RunStart -and !$begin) -or ($null -ne $item.RunEnd -and !$finish) -or
                ($begin -and $finish -and $finish -lt $begin)) { $codes['InvalidRunTime']++ }
            $row = [pscustomobject]@{
                PipelineName = $item.PipelineName
                RunId        = $id
                RunGroupId   = $item.RunGroupId
                IsLatest     = $item.IsLatest
                LastUpdated  = $updated
                RunStart     = $begin
                RunEnd       = $finish
                Status       = $status
            }
            if ($byId.ContainsKey($id)) {
                foreach ($field in 'PipelineName','Status','RunStart','RunEnd','RunGroupId','IsLatest','LastUpdated') {
                    if (![object]::Equals($row.$field, $byId[$id].$field)) { throw [IO.InvalidDataException]::new('Conflicting pipeline observations.') }
                }
                continue
            }
            $byId[$id] = $row
            $name = [string]$item.PipelineName
            if ($status -eq 'Succeeded' -and $finish -and $finish -ge $begin -and $finish -gt $lastSuccess[$name]) {
                $lastSuccess[$name] = $finish
            }
            $row
        })
    $incomplete = $runs.Count -gt $MaxRuns -or $codes.Count -gt 0
    $selected = 0
    $remaining = 20000
    $copies = @(foreach ($run in $runs | Sort-Object LastUpdated -Descending | Select-Object -First $MaxRuns) {
            if (!$remaining) {
                $codes['EvidenceLimit']++
                $incomplete = $true
                break
            }
            $selected++
            $argsForRun = $scope + @{
                PipelineRunId    = $run.RunId
                RunStartedAfter  = $start
                RunStartedBefore = $End
            }
            try { $activities = @(Invoke-SHIRRead Get-AzDataFactoryV2ActivityRun $argsForRun $Context -MaxResults $remaining) }
            catch {
                $code = Get-SHIRFailureCode $_
                $codes[$code]++
                $failures++
                $incomplete = $true
                if ($code -eq 'EvidenceLimit') { break }
                continue
            }
            $remaining -= $activities.Count
            # Charge the raw provider rows against the limit, then use one consistent
            # list of attempts for the breakdown, failure counts and copy observations.
            $seen = @{}
            $unique = [Collections.Generic.List[object]]::new()
            foreach ($activity in $activities) {
                $parent = $activity.PipelineRunId
                if (($null -ne $parent -and (($parent -isnot [string] -and $parent -isnot [guid]) -or
                    ![string]::Equals([string]$parent, $run.RunId, [StringComparison]::OrdinalIgnoreCase))) -or
                    ($null -ne $activity.PipelineName -and ![object]::Equals($activity.PipelineName, $run.PipelineName))) {
                    throw [IO.InvalidDataException]::new('Conflicting activity parent.')
                }
                $observation = if ($activity.ActivityType -eq 'Copy') {
                    ConvertTo-SHIRCopyObservation $activity $run $IntegrationRuntimeName $ActivityRoles
                }
                if ($null -ne $activity.ActivityRunId) {
                    $key = Get-SHIRActivityKey $run.RunId $activity
                    $entry = @{Row=$activity; Result=$observation}
                    if ($seen.ContainsKey($key)) {
                        if (!(Test-SHIRActivityReplay $seen[$key] $entry)) {
                            throw [IO.InvalidDataException]::new('Conflicting activity observations.')
                        }
                        continue
                    }
                    $seen[$key] = $entry
                }
                $unique.Add($activity)
                if ($activity.Status -eq 'Failed') {
                    $hint = Get-SHIRFailureHint $activity.Error
                    $issues.Add([pscustomobject]@{
                            Pipeline  = $run.PipelineName
                            Activity  = $activity.ActivityName
                            Category  = $hint.Category
                            NextCheck = $hint.NextCheck
                        })
                }
                if ($observation.Incomplete) { $incomplete = $true }
                if ($observation.Copy) { $observation.Copy }
            }
            $breakdowns.Add((Get-SHIRPipelineBreakdown -Run $run -Activities $unique.ToArray()))
        })
    $failed = @($runs | Where-Object Status -EQ Failed)
    $success = @($runs | Where-Object Status -EQ Succeeded).Count
    $finished = $success + $failed.Count
    $durations = @(foreach ($run in $runs) {
            if ($run.RunStart -and $run.RunEnd -and $run.Status -in 'Succeeded', 'Failed', 'Cancelled') {
                $seconds = ($run.RunEnd - $run.RunStart).TotalSeconds
                if ($seconds -ge 0) { [pscustomobject]@{Pipeline = $run.PipelineName; Seconds = $seconds } }
            }
        })
    $successfulCopies = @($copies | Where-Object Status -EQ Succeeded)
    $totals = @{}
    foreach ($field in 'BytesRead', 'FilesRead', 'FilesWritten') {
        $observed = @($successfulCopies | Where-Object { $null -ne $_.$field })
        $totals[$field] = [pscustomobject]@{
            Observed = $observed.Count
            Total    = $(if ($observed.Count) { ($observed | Measure-Object -Property $field -Sum).Sum })
        }
    }
    $written = @($copies | Where-Object { $null -ne $_.Bytes -and $_.Status -eq 'Succeeded' })
    $timed = @($written | Where-Object { $_.Seconds -gt 0 })
    $copyTime = ($timed | Measure-Object Seconds -Sum).Sum
    [pscustomobject]@{
        ObservedRuns           = @(foreach ($run in $runs) {
                [pscustomobject]@{
                    GroupId  = $run.RunGroupId
                    IsLatest = $run.IsLatest
                    Pipeline = $run.PipelineName
                    RunId    = $run.RunId
                    Status   = $run.Status
                    Start    = $run.RunStart
                    End      = $run.RunEnd
                }
            })
        Journeys               = @(Get-SHIRJourney -Pipeline @{Copies = $copies; Incomplete = $incomplete })
        FailureDiagnostics     = @(foreach ($bucket in $issues | Group-Object Pipeline, Activity, Category) {
                $first = $bucket.Group[0]
                [pscustomobject]@{
                    Pipeline               = $first.Pipeline
                    Activity               = $first.Activity
                    Category               = $first.Category
                    Occurrences            = $bucket.Count
                    LastPipelineSuccessUtc = $lastSuccess[[string]$first.Pipeline]
                    NextCheck              = $first.NextCheck
                }
            })
        RunBreakdowns          = $breakdowns.ToArray()
        RoleTotals             = @(foreach ($group in $successfulCopies | Group-Object Role) {
                $known = @($group.Group | Where-Object { $null -ne $_.Bytes })
                [pscustomobject]@{
                    Role      = $group.Name
                    Copies    = $group.Count
                    WithBytes = $known.Count
                    Bytes     = $(if ($known.Count) { ($known | Measure-Object Bytes -Sum).Sum })
                }
            })
        InspectionErrors       = $codes
        TransferTotals         = $totals
        SuccessfulCopies       = $successfulCopies.Count
        FailedCopies           = @($copies | Where-Object Status -EQ Failed).Count
        LargestCopies          = @($written | Sort-Object Bytes -Descending | Select-Object -First 5)
        WindowBasis            = 'LastUpdated'
        FactorySucceeded       = $success
        FactoryCancelled       = @($runs | Where-Object Status -EQ Cancelled).Count
        FactoryInProgress      = @($runs | Where-Object Status -EQ InProgress).Count
        SuccessPercent         = $(if ($finished -and !$codes.InvalidRunStatus) { [math]::Round(100 * $success / $finished, 2) })
        MeanRunSeconds         = ($durations | Measure-Object Seconds -Average).Average
        P95RunSeconds          = Get-SHIRPercentile95 $durations.Seconds
        LongestRuns            = @($durations | Sort-Object Seconds -Descending | Select-Object -First 5)
        FailuresByPipeline     = @($failed | Group-Object PipelineName | Sort-Object Count -Descending | Select-Object Name, Count)
        SuccessfulCopyBytes    = $(if ($written.Count) { ($written | Measure-Object Bytes -Sum).Sum })
        CopiesWithBytes        = $written.Count
        TimedCopies            = $timed.Count
        WeightedBytesPerSecond = $(if ($copyTime) { ($timed | Measure-Object Bytes -Sum).Sum / $copyTime })
        P95CopySeconds         = Get-SHIRPercentile95 $successfulCopies.Seconds
        P95QueueSeconds        = Get-SHIRPercentile95 $successfulCopies.QueueSeconds
        SlowestCopies          = @($copies | Where-Object { $null -ne $_.Seconds } | Sort-Object Seconds -Descending | Select-Object -First 5)
        WindowStart            = $start
        WindowEnd              = $End
        MaxRuns                = $MaxRuns
        FactoryRuns            = $runs.Count
        FactoryFailures        = $failed.Count
        RunsInspected          = $selected - $failures
        RunsSelected           = $selected
        RunsFailedToInspect    = $failures
        RunsNotSelected        = $runs.Count - $selected
        Incomplete             = $incomplete
        Copies                 = @($copies)
        MeanKBps               = ($copies | Where-Object { $null -ne $_.KBps } | Measure-Object KBps -Average).Average
    }
}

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
    if ($details -is [array] -or $details.effectiveIntegrationRuntime -isnot [string] -or
        [string]::IsNullOrWhiteSpace($details.effectiveIntegrationRuntime)) {
        return @{Incomplete = $true; Copy = $null}
    }
    if (($details.effectiveIntegrationRuntime -split ' \(')[0] -ne $IntegrationRuntimeName) {
        return @{Incomplete = $false; Copy = $null}
    }
    $invalid = $false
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
            RetryAttempt = $(if ([string]$activity.RetryAttempt -match '\A[0-9]{1,9}\z') { [int]$activity.RetryAttempt })
            StartUtc     = $activity.ActivityRunStart
            EndUtc       = $activity.ActivityRunEnd
            RunStatus    = $run.Status
            Activity     = $activity.ActivityName
            RunId        = $run.RunId
            Role         = $ActivityRoles[$roleKey] ?? $ActivityRoles[[string]$activity.ActivityName] ?? 'Unclassified'
            Pipeline     = $run.PipelineName
            Status       = $activity.Status
            FailureType  = $failureType
        })
    @{Incomplete = $invalid; Copy = $copy}
}

function Get-SHIRPipelineSummary {
    param($Runs, $Scope, $Start, $End, $MaxRuns, $Context, $IntegrationRuntimeName, $ActivityRoles)
    $ErrorActionPreference = 'Stop'
    $breakdowns = [Collections.Generic.List[object]]::new()
    $incomplete = $runs.Count -gt $MaxRuns
    $failures = 0
    $codes = @{}
    $issues = [Collections.Generic.List[object]]::new()
    $lastSuccess = @{}
    foreach ($run in $runs) {
        if (($run.RunId -isnot [string] -and $run.RunId -isnot [guid]) -or
            [string]$run.RunId -cnotmatch '\A[A-Za-z0-9_-]{1,128}\z') { throw 'Invalid pipeline run ID.' }
        $name = [string]$run.PipelineName
        if ($run.Status -eq 'Succeeded' -and $run.RunEnd) {
            $utc = ([datetimeoffset]$run.RunEnd).UtcDateTime
            if ($utc -gt $lastSuccess[$name]) { $lastSuccess[$name] = $utc }
        }
    }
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
            $breakdowns.Add((Get-SHIRPipelineBreakdown -Run $run -Activities $activities))
            foreach ($activity in $activities) {
                if ($activity.Status -eq 'Failed') {
                    $hint = Get-SHIRFailureHint $activity.Error
                    $issues.Add([pscustomobject]@{
                            Pipeline  = $run.PipelineName
                            Activity  = $activity.ActivityName
                            Category  = $hint.Category
                            NextCheck = $hint.NextCheck
                        })
                }
                if ($activity.ActivityType -ne 'Copy') { continue }
                $observation = ConvertTo-SHIRCopyObservation $activity $run $IntegrationRuntimeName $ActivityRoles
                if ($observation.Incomplete) { $incomplete = $true }
                if ($observation.Copy) { $observation.Copy }
            }
        })
    $failed = @($runs | Where-Object Status -EQ Failed)
    $success = @($runs | Where-Object Status -EQ Succeeded).Count
    $finished = $success + $failed.Count
    $durations = @(foreach ($run in $runs) {
            if ($run.RunStart -and $run.RunEnd -and $run.Status -in 'Succeeded', 'Failed', 'Cancelled') {
                $seconds = ([datetimeoffset]$run.RunEnd - [datetimeoffset]$run.RunStart).TotalSeconds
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
        SuccessPercent         = $(if ($finished) { [math]::Round(100 * $success / $finished, 2) })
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

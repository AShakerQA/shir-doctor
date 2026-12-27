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

function Test-SHIRCopyInterval($Start, $Finish, $ParentStart, $ParentEnd, $Seconds, $QueueSeconds) {
    # Inclusive parent bounds, independent of the factory's LastUpdated window.
    # Check a lone endpoint too. Older summaries can omit either or both times.
    if ($Start -and $Finish -and $Finish -lt $Start) { return $false }
    foreach ($stamp in $Start, $Finish) {
        if ($stamp -and (($ParentStart -and $stamp -lt $ParentStart) -or
            ($ParentEnd -and $stamp -gt $ParentEnd))) { return $false }
    }
    # Each reported duration must fit the known interval. They can overlap.
    # A provider can report a fraction of a second as the next whole second.
    $left = $Start ?? $ParentStart
    $right = $Finish ?? $ParentEnd
    if ($left -and $right) {
        $ceiling = [math]::Ceiling(($right - $left).TotalSeconds)
        foreach ($duration in $Seconds, $QueueSeconds) {
            if ($null -ne $duration -and (![SHIRMeasurement]::IsValid($duration, $false) -or $duration -gt $ceiling)) { return $false }
        }
    }
    return $true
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
    $begin = $Parent.Start
    $end = $Parent.End
    if ($null -ne $begin -and ($begin -isnot [datetime] -or $begin.Kind -eq 'Local')) {
        $begin = ConvertTo-SHIRUtcDate $begin
        if (!$begin) { return $false }
    }
    if ($null -ne $end -and ($end -isnot [datetime] -or $end.Kind -eq 'Local')) {
        $end = ConvertTo-SHIRUtcDate $end
        if (!$end) { return $false }
    }
    if (!(Test-SHIRCopyInterval $start $finish $begin $end $Copy.Seconds $Copy.QueueSeconds)) { return $false }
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

function Test-SHIRInspectionEvidence($Pipeline, [switch]$RequireCounts) {
    if (!$Pipeline -or $Pipeline.InspectionErrors.InvalidCopyTime -or
        $Pipeline.InspectionErrors.InvalidActivityType -or $Pipeline.InspectionErrors.InvalidCopyLabel) { return $false }
    $keys = if ($Pipeline -is [Collections.IDictionary]) { $Pipeline.psbase.Keys } else { $Pipeline.PSObject.Properties.Name }
    if (($RequireCounts -or $keys -contains 'Incomplete') -and $Pipeline.Incomplete -isnot [bool]) { return $false }
    if (!$Pipeline.Incomplete -and $null -ne $Pipeline.InspectionErrors) {
        $errors = $Pipeline.InspectionErrors
        $reasons = if ($errors -is [Collections.IDictionary]) { $errors.psbase.Keys } else { $errors.PSObject.Properties.Name }
        foreach ($reason in $reasons) {
            if (!(Test-SHIRMeasurement $errors.$reason -Whole) -or $errors.$reason -ne 0) { return $false }
        }
    }
    # Older standalone summaries may have no inspection counters. Once reported,
    # reconcile the whole set before accepting a claim of complete coverage.
    $inspection = 'RunsSelected', 'RunsInspected', 'RunsNotSelected', 'RunsFailedToInspect'
    $hasCounts = $RequireCounts
    foreach ($key in $inspection) {
        if ($keys -contains $key) { $hasCounts = $true; break }
    }
    if (!$hasCounts) { return $true }
    foreach ($key in $inspection + 'FactoryRuns') {
        if (!(Test-SHIRMeasurement $Pipeline.$key -Whole)) { return $false }
    }
    # The evidence budget can stop collection early, never above the requested cap.
    if ($keys -contains 'MaxRuns' -and (!(Test-SHIRMeasurement $Pipeline.MaxRuns -Whole) -or
        $Pipeline.MaxRuns -lt 1 -or $Pipeline.MaxRuns -gt 5000 -or $Pipeline.RunsSelected -gt $Pipeline.MaxRuns)) { return $false }
    $classified = 0
    foreach ($key in 'FactoryFailures', 'FactorySucceeded', 'FactoryInProgress', 'FactoryCancelled') {
        if ($keys -notcontains $key -and !($RequireCounts -and $key -eq 'FactoryFailures')) { continue }
        if (!(Test-SHIRMeasurement $Pipeline.$key -Whole)) { return $false }
        $classified += $Pipeline.$key
    }
    if ($classified -gt $Pipeline.FactoryRuns -or
        $Pipeline.RunsSelected + $Pipeline.RunsNotSelected -ne $Pipeline.FactoryRuns -or
        $Pipeline.RunsInspected + $Pipeline.RunsFailedToInspect -ne $Pipeline.RunsSelected -or
        ($Pipeline.Copies.Count -and !$Pipeline.RunsInspected)) { return $false }
    if (!$Pipeline.Incomplete -and ($Pipeline.RunsNotSelected -or $Pipeline.RunsFailedToInspect)) { return $false }
    return $true
}

function Test-SHIRFactoryEvidence($Pipeline, [switch]$CheckCopies, $ReportEnd, [switch]$RequireCounts) {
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
    return Test-SHIRCopySet $Pipeline $byId -RequireCounts:$RequireCounts
}

function Test-SHIRCopyPercentile($Pipeline, $Field, $Claim) {
    if (!(Test-SHIRMeasurement $Claim)) { return $false }
    if ($null -eq $Pipeline.Copies) { return $true }
    $values = @(foreach ($copy in $Pipeline.Copies) {
            if (!'Succeeded'.Equals($copy.Status) -or $null -eq $copy.$Field) { continue }
            if (![SHIRMeasurement]::IsValid($copy.$Field, $false)) { return $false }
            $copy.$Field
        })
    return (Get-SHIRPercentile95 $values) -eq $Claim
}

function Test-SHIRQueuePercentile($Pipeline) {
    return $null -eq $Pipeline.P95QueueSeconds -or
        (Test-SHIRCopyPercentile $Pipeline QueueSeconds $Pipeline.P95QueueSeconds)
}

function Test-SHIRWriteTotals($Pipeline) {
    # A legacy summary without copy detail cannot be reconciled. Missing bytes
    # contribute no count, while a recorded zero is a measured write.
    if ($null -eq $Pipeline.Copies) { return $true }
    $fields = @(Get-SHIRFieldName $Pipeline)
    if ($fields -notcontains 'CopiesWithBytes' -and $fields -notcontains 'SuccessfulCopyBytes' -and
        $fields -notcontains 'SuccessfulCopies') { return $true }
    $observed = $successful = 0
    $bytes = 0.0
    foreach ($copy in $Pipeline.Copies) {
        if (!'Succeeded'.Equals($copy.Status)) { continue }
        $successful++
        if ($null -eq $copy.Bytes) { continue }
        if (![SHIRMeasurement]::IsValid($copy.Bytes, $true)) { return $false }
        $observed++
        $bytes += $copy.Bytes
    }
    foreach ($key in 'SuccessfulCopies','CopiesWithBytes') {
        if ($fields -notcontains $key) { continue }
        $expected = if ($key -eq 'SuccessfulCopies') { $successful } else { $observed }
        if (![SHIRMeasurement]::IsValid($Pipeline.$key, $true) -or $expected -ne $Pipeline.$key) { return $false }
    }
    if ($fields -notcontains 'SuccessfulCopyBytes') { return $true }
    if (!$observed) { return $null -eq $Pipeline.SuccessfulCopyBytes }
    return [SHIRMeasurement]::IsValid($Pipeline.SuccessfulCopyBytes, $true) -and $bytes -eq $Pipeline.SuccessfulCopyBytes
}

function Get-SHIRRoleTotal($SuccessfulCopies) {
    foreach ($group in $SuccessfulCopies | Group-Object Role) {
        $known = @($group.Group | Where-Object { $null -ne $_.Bytes })
        [pscustomobject]@{
            Role      = $group.Name
            Copies    = $group.Count
            WithBytes = $known.Count
            Bytes     = $(if ($known.Count) { ($known | Measure-Object Bytes -Sum).Sum })
        }
    }
}

function Test-SHIRRoleSummary($Pipeline, [switch]$AllowLegacy) {
    # Older presentation-only inputs may contain just one side of the comparison.
    if ($AllowLegacy -and !(Test-SHIRWriteTotals $Pipeline)) { return $false }
    if ($AllowLegacy -and ($null -eq $Pipeline.Copies -or $null -eq $Pipeline.RoleTotals)) { return $true }
    if ($Pipeline.RoleTotals -isnot [array]) { return $false }
    $successful = @(foreach ($copy in $Pipeline.Copies) {
            if (!'Succeeded'.Equals($copy.Status)) { continue }
            if ($null -eq $copy.Role -or ($null -ne $copy.Bytes -and ![SHIRMeasurement]::IsValid($copy.Bytes, $true))) { return $false }
            $copy
        })
    $byRole = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($total in Get-SHIRRoleTotal $successful) { $byRole[$total.Role] = $total }
    foreach ($row in $Pipeline.RoleTotals) {
        if ($row.Role -isnot [string] -or !$byRole.ContainsKey($row.Role)) { return $false }
        $expected = $byRole[$row.Role]
        foreach ($name in 'Copies','WithBytes','Bytes') {
            if ($null -ne $expected.$name -and ![SHIRMeasurement]::IsValid($row.$name, $true)) { return $false }
            if ($expected.$name -ne $row.$name) { return $false }
        }
        $null = $byRole.Remove($row.Role)
    }
    return !$byRole.psbase.Count
}

function Get-SHIRIntervalKey($Start, $Finish) {
    if ($Start -isnot [datetime] -or $Start.Kind -eq 'Local') { $Start = ConvertTo-SHIRUtcDate $Start }
    if ($Finish -isnot [datetime] -or $Finish.Kind -eq 'Local') { $Finish = ConvertTo-SHIRUtcDate $Finish }
    if ($Start -and $Finish -and $Start -le $Finish) { return "$($Start.Ticks)/$($Finish.Ticks)" }
}

function Get-SHIRPartialMatchCount($Slots, $Requests) {
    # Legacy rows can retain either endpoint or only a duration. Index each
    # remaining interval under the three ways a partial row could identify it.
    $choices = @{}
    $seconds = [Collections.Generic.List[double]]::new()
    foreach ($time in $Slots.Keys) {
        if (!$Slots[$time]) { continue }
        $left, $right = $time.Split('/')
        $duration = [math]::Ceiling([timespan]::FromTicks([long]$right - [long]$left).TotalSeconds)
        foreach ($key in "$left/", "/$right", '/') {
            if (!$choices.ContainsKey($key)) { $choices[$key] = [Collections.Generic.List[int]]::new() }
            for ($i = 0; $i -lt $Slots[$time]; $i++) { $choices[$key].Add($seconds.Count + $i) }
        }
        for ($i = 0; $i -lt $Slots[$time]; $i++) { $seconds.Add($duration) }
    }

    # With a single endpoint group, match shortest durations first in one pass.
    $endpoint = $Requests[0].Endpoint
    if (!@($Requests | Where-Object Endpoint -NE $endpoint).Count) {
        if (!$choices.ContainsKey($endpoint)) { return 0 }
        $ordered = @($Requests.Duration | Sort-Object)
        $matched = 0
        foreach ($length in @($choices[$endpoint] | ForEach-Object { $seconds[$_] } | Sort-Object)) {
            if ($length -ge $ordered[$matched]) { $matched++ }
            if ($matched -eq $ordered.Count) { break }
        }
        return $matched
    }

    # A start-only row and an end-only row may compete for one interval.
    # Use an augmenting path so a flexible earlier assignment can move to
    # another compatible interval without crediting the same activity twice.
    $owner = @{}
    foreach ($request in $Requests) {
        $pending = [Collections.Generic.Queue[object]]::new()
        $pending.Enqueue($request)
        $via = @{}
        $free = $null
        while ($pending.Count -and $null -eq $free) {
            $current = $pending.Dequeue()
            foreach ($index in $choices[$current.Endpoint]) {
                if ($via.ContainsKey($index) -or $seconds[$index] -lt $current.Duration) { continue }
                $via[$index] = $current
                if (!$owner.ContainsKey($index)) { $free = $index; break }
                $pending.Enqueue($owner[$index])
            }
        }
        while ($null -ne $free) {
            $next = $via[$free].Assigned
            $owner[$free] = $via[$free]
            $owner[$free].Assigned = $free
            $free = $next
        }
    }
    return $owner.Count
}

function Test-SHIRCopySet($Pipeline, $ById, $Deliveries, [switch]$RequireCounts) {
    if (!(Test-SHIRInspectionEvidence $Pipeline -RequireCounts:$RequireCounts)) { return $false }
    # Legacy summaries may omit runs or include only queue measurements.
    $hasRuns = $null -ne $Pipeline.ObservedRuns
    $keys = if ($Pipeline -is [Collections.IDictionary]) { $Pipeline.psbase.Keys } else { $Pipeline.PSObject.Properties.Name }
    # A historical aggregate with no copy list has no rows to reconcile.
    if (!$RequireCounts -and $null -eq $Deliveries -and $keys -notcontains 'Copies') { return $true }
    $activities = @{}
    $perRun = @{}
    $slots = @{}
    $untimed = @{}
    $partial = @{}
    if ($hasRuns -and $null -ne $Pipeline.RunBreakdowns) {
        if ($Pipeline.RunBreakdowns -isnot [array] -or ($null -ne $Pipeline.RunsInspected -and
            $Pipeline.RunBreakdowns.Count -ne $Pipeline.RunsInspected)) { return $false }
        foreach ($detail in $Pipeline.RunBreakdowns) {
            if ($null -eq $detail.RunId -or $detail.RunId.GetType() -notin [string],[guid],[int],[long] -or
                ![SHIRMeasurement]::IsValid($detail.Activities, $true)) { return $false }
            $id = [string]$detail.RunId
            if (!$ById.ContainsKey($id) -or $activities.ContainsKey($id) -or
                ($null -ne $detail.Pipeline -and ![object]::Equals($ById[$id].Pipeline, $detail.Pipeline))) { return $false }
            $activities[$id] = $detail.Activities
            # Legacy breakdowns can supply a count alone. With interval detail,
            # a timed Lookup cannot serve as evidence for an attributed Copy.
            $fields = Get-SHIRFieldName $detail
            if ($fields -notcontains 'Intervals' -and $fields -notcontains 'Untimed') { continue }
            if ($detail.Intervals -isnot [array] -or ![SHIRMeasurement]::IsValid($detail.Untimed, $true) -or
                $detail.Intervals.Count + $detail.Untimed -ne $detail.Activities) { return $false }
            $untimed[$id] = $detail.Untimed
            $slots[$id] = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
            foreach ($span in $detail.Intervals) {
                if ($span.Type -isnot [string] -or !$span.Type.Equals('Copy', [StringComparison]::OrdinalIgnoreCase)) { continue }
                if ($span.Status -isnot [string] -or [array]::IndexOf($script:shirCopyStates, $span.Status) -lt 0 -or
                    ($null -ne $span.Name -and $span.Name -isnot [string])) { continue }
                $time = Get-SHIRIntervalKey $span.StartUtc $span.EndUtc
                if (!$time) { continue }
                $key = "$($span.Status)/$($span.Name)"
                if (!$slots[$id][$key]) { $slots[$id][$key] = @{} }
                $slots[$id][$key][$time]++
            }
        }
    }
    $hasTotals = $keys -contains 'SuccessfulCopies' -or $keys -contains 'FailedCopies'
    $totals = $Pipeline.TransferTotals
    $files = $totals.FilesWritten
    if ($null -ne $totals -and $null -eq $files) {
        $fields = if ($totals -is [Collections.IDictionary]) { $totals.psbase.Keys } else { $totals.PSObject.Properties.Name }
        if ($fields -contains 'FilesWritten') { return $false }
    }
    $counts = @{}
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $observed = 0
    $total = 0.0
    foreach ($copy in $Pipeline.Copies) {
        if ($null -ne $copy.Role -and !'Unclassified'.Equals($copy.Role) -and
            !(Test-SHIRExactName $copy.Role $script:shirActivityRoles)) { return $false }
        if (($null -ne $copy.Activity -and !(Test-SHIRAttributionLabel $copy.Activity)) -or
            ($null -ne $copy.Pipeline -and !(Test-SHIRAttributionLabel $copy.Pipeline))) { return $false }
        if (!$hasRuns -and ($null -ne $copy.StartUtc -or $null -ne $copy.EndUtc) -and
            !(Test-SHIRCopyEvidence $copy -WithoutParent)) { return $false }
        if (!$hasRuns -and !$hasTotals -and $null -eq $files -and $null -eq $copy.Status) { continue }
        if ($copy.Status -isnot [string] -or [array]::IndexOf($script:shirCopyStates, $copy.Status) -lt 0) { return $false }
        $counts[$copy.Status]++
        if ($hasRuns) {
            # Standalone schedules also support integer run IDs.
            if ($copy.RunId -isnot [string] -and $copy.RunId -isnot [guid] -and
                !($null -ne $Deliveries -and ($copy.RunId -is [int] -or $copy.RunId -is [long]))) { return $false }
            $id = [string]$copy.RunId
            if (!(Test-SHIRCopyEvidence $copy $ById[$id] $seen)) { return $false }
            # A breakdown includes other runtimes and non-copy activities, so
            # it supplies an upper bound rather than an exact copy count.
            $perRun[$id]++
            if ($null -ne $Pipeline.RunBreakdowns -and $perRun[$id] -gt $activities[$id]) { return $false }
            if ($slots.ContainsKey($id)) {
                $key = "$($copy.Status)/$($copy.Activity)"
                $slot = $slots[$id][$key]
                if ($null -ne $copy.StartUtc -and $null -ne $copy.EndUtc) {
                    $time = Get-SHIRIntervalKey $copy.StartUtc $copy.EndUtc
                    if (!$slot -or !$slot[$time]) { return $false }
                    $slot[$time]--
                }
                else {
                    $untimed[$id]--
                    if ($slot) {
                        if (!$partial[$id]) { $partial[$id] = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal) }
                        if (!$partial[$id][$key]) { $partial[$id][$key] = [Collections.Generic.List[object]]::new() }
                        $left = (ConvertTo-SHIRUtcDate $copy.StartUtc).Ticks
                        $right = (ConvertTo-SHIRUtcDate $copy.EndUtc).Ticks
                        $partial[$id][$key].Add(@{
                            Endpoint = "$left/$right"
                            Duration = [math]::Max([double]$copy.Seconds, [double]$copy.QueueSeconds)
                            Assigned = $null
                        })
                    }
                }
            }
            if ($null -ne $Pipeline.RunsInspected -and $perRun.psbase.Count -gt $Pipeline.RunsInspected) { return $false }
        }
        if ($copy.Status -ne 'Succeeded') { continue }
        # TransferTotals spans every successful attributed copy, including archives.
        if ($null -ne $files -and $null -ne $copy.FilesWritten) {
            if (![SHIRMeasurement]::IsValid($copy.FilesWritten, $true)) { return $false }
            $observed++
            $total += $copy.FilesWritten
        }
        if ($null -ne $Deliveries -and $hasRuns -and 'Delivery'.Equals($copy.Role)) {
            if (!$Deliveries.ContainsKey($id)) { $Deliveries[$id] = [Collections.Generic.List[object]]::new() }
            $Deliveries[$id].Add($copy)
        }
    }
    # Older copy rows can omit timestamps even when the breakdown is timed.
    # Reserve exact matches first. Only use a remaining slot if every endpoint
    # present on the partial row agrees. Do not assign a slot twice.
    foreach ($id in $untimed.Keys) {
        $missing = -$untimed[$id]
        if ($missing -le 0) { continue }
        foreach ($key in $partial[$id].psbase.Keys) {
            $missing -= Get-SHIRPartialMatchCount $slots[$id][$key] $partial[$id][$key]
            if ($missing -le 0) { break }
        }
        if ($missing -gt 0) { return $false }
    }
    foreach ($key in 'SuccessfulCopies','FailedCopies') {
        if ($keys -notcontains $key) { continue }
        $status = if ($key -eq 'SuccessfulCopies') { 'Succeeded' } else { 'Failed' }
        if (!(Test-SHIRMeasurement $Pipeline.$key -Whole) -or $Pipeline.$key -ne [int]$counts[$status]) { return $false }
    }
    if ($keys -contains 'RoleTotals' -and !(Test-SHIRRoleSummary $Pipeline)) { return $false }
    if ($RequireCounts) {
        if (!(Test-SHIRQueuePercentile $Pipeline) -or !(Test-SHIRWriteTotals $Pipeline)) { return $false }
        if ($null -ne $Pipeline.P95CopySeconds -and
            !(Test-SHIRCopyPercentile $Pipeline Seconds $Pipeline.P95CopySeconds)) { return $false }
    }
    if ($null -ne $files) {
        if (!(Test-SHIRMeasurement $files.Observed -Whole) -or $files.Observed -ne $observed) { return $false }
        if (!$observed) { return $null -eq $files.Total }
        if (!(Test-SHIRMeasurement $files.Total -Whole) -or $files.Total -ne $total) { return $false }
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
    if ($details -is [array] -or !(Test-SHIRAttributionLabel $label) -or
        $label -cnotmatch '\A(?<runtime>[A-Za-z0-9-]{1,63})(?: \((?=\S)(?:[^()]|\([^()]+\))+(?<!\s)\))?\z') {
        return @{Incomplete = $true; Copy = $null}
    }
    if (!$Matches.runtime.Equals($IntegrationRuntimeName, [StringComparison]::OrdinalIgnoreCase)) {
        return @{Incomplete = $false; Copy = $null}
    }
    # Never turn an array into a name through PowerShell string interpolation.
    # Legacy observations without labels can still contribute unclassified totals.
    if ((($null -ne $activity.ActivityName -or $ActivityRoles.psbase.Count) -and !(Test-SHIRAttributionLabel $activity.ActivityName)) -or
        (($null -ne $run.PipelineName -or $ActivityRoles.psbase.Count) -and !(Test-SHIRAttributionLabel $run.PipelineName))) {
        return @{Incomplete = $true; InvalidLabel = $true; Copy = $null}
    }
    $status = $activity.Status
    $invalid = $status -isnot [string] -or [array]::IndexOf($script:shirCopyStates, $status) -lt 0
    if ($invalid) { $status = $null }
    $startUtc = ConvertTo-SHIRUtcDate $activity.ActivityRunStart
    $endUtc = ConvertTo-SHIRUtcDate $activity.ActivityRunEnd
    $invalidTime = ($null -ne $activity.ActivityRunStart -and !$startUtc) -or ($null -ne $activity.ActivityRunEnd -and !$endUtc)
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
    if (!(Test-SHIRCopyInterval $startUtc $endUtc $Run.RunStart $Run.RunEnd $values.Seconds $values.QueueSeconds) -or
        ($invalidTime -and $status -eq 'Succeeded')) {
        return @{Incomplete = $true; InvalidTime = $true; Copy = $null}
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
    @{Incomplete = ($invalid -or $invalidTime); InvalidTime = $invalidTime; Copy = $copy}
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
    # Two discarded copies can carry different reasons. Losing either reason
    # on replay could change the outcome when partial evidence is allowed.
    foreach ($field in 'Incomplete','InvalidTime','InvalidLabel','Copy') {
        if ([bool]$First.Result.$field -ne [bool]$Next.Result.$field) { return $false }
    }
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
                # Keep the same displayed spelling in either replay order.
                if ([string]::CompareOrdinal($id, $byId[$id].RunId) -lt 0) { $byId[$id].RunId = $id }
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
    # Sort tied updates using the same case-insensitive identity as replay
    # reconciliation. Adding a differently cased replay cannot change selection.
    [string[]]$ids = @($byId.Keys)
    [array]::Sort($ids, [StringComparer]::OrdinalIgnoreCase)
    $copies = @(foreach ($run in $byId[$ids] | Sort-Object LastUpdated -Descending -Stable | Select-Object -First $MaxRuns) {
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
                $type = $activity.ActivityType
                $observation = if (!(Test-SHIRAttributionLabel $type)) {
                    $codes['InvalidActivityType']++
                    $incomplete = $true
                }
                elseif ($type.Equals('Copy', [StringComparison]::OrdinalIgnoreCase)) {
                    ConvertTo-SHIRCopyObservation $activity $run $IntegrationRuntimeName $ActivityRoles
                }
                if ($null -ne $activity.ActivityRunId) {
                    $key = Get-SHIRActivityKey $run.RunId $activity
                    $entry = @{Row=$activity; Result=$observation}
                    if ($seen.ContainsKey($key)) {
                        if (!(Test-SHIRActivityReplay $seen[$key] $entry)) {
                            throw [IO.InvalidDataException]::new('Conflicting activity observations.')
                        }
                        # The same key covers an absent attempt and explicit zero.
                        # Preserve the observed zero in either order, never invent one.
                        if ($null -ne $observation.Copy.RetryAttempt) {
                            $seen[$key].Result.Copy.RetryAttempt = $observation.Copy.RetryAttempt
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
                if ($observation.InvalidLabel) { $codes['InvalidCopyLabel']++ }
                if ($observation.InvalidTime) { $codes['InvalidCopyTime']++ }
                if ($observation.Incomplete) {
                    if (!$observation.InvalidLabel -and !$observation.InvalidTime) { $codes['IncompleteCopy']++ }
                    $incomplete = $true
                }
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
        RoleTotals             = @(Get-SHIRRoleTotal $successfulCopies)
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

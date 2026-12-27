function Format-SHIRTransferSummary($Pipeline) {
    if (!$Pipeline.SuccessfulCopies -and !$Pipeline.RoleTotals -and $null -eq $Pipeline.SuccessfulCopyBytes) { return }

    if (!(Test-SHIRRoleSummary $Pipeline -AllowLegacy)) {
        return '<p class="note">Inconsistent stage totals. See individual copy observations.</p>'
    }
    $rows = @($Pipeline.RoleTotals ?? @())
    if ($rows.Count -ne 1) {
        $rows += [pscustomobject]@{
            Role      = 'All stages'
            Copies    = $Pipeline.SuccessfulCopies
            WithBytes = $Pipeline.CopiesWithBytes
            Bytes     = $Pipeline.SuccessfulCopyBytes
        }
    }
    Format-SHIRTable 'Successful transfers on this runtime' $rows ([ordered]@{
            Role      = 'Role'
            Copies    = 'Copies'
            WithBytes = 'With size data'
            Bytes     = 'Observed writes'
        })
    $metrics = @(
        if ($null -ne $Pipeline.WeightedBytesPerSecond -and (Test-SHIRWriteRate $Pipeline)) { "Weighted write rate $(Format-SHIRSize $Pipeline.WeightedBytesPerSecond)/s" }
        if (Test-SHIRCopyPercentile $Pipeline Seconds $Pipeline.P95CopySeconds) { "P95 copy $(Format-SHIRCell $Pipeline.P95CopySeconds) s" }
        if ($null -ne $Pipeline.P95QueueSeconds -and (Test-SHIRQueuePercentile $Pipeline)) { "P95 queue $(Format-SHIRCell $Pipeline.P95QueueSeconds -Exact) s" }
    )
    if ($metrics) { "<p class='note'>$($metrics -join ' &middot; ')</p>" }
    if ($rows.Role -contains 'Unclassified') {
        '<p class="note">Map activity roles to distinguish delivery from archive writes.</p>'
    }
    elseif ($rows.Count -gt 1) {
        '<p class="note">Stage totals can count writes of the same payload more than once.</p>'
    }
}

function Get-SHIRTransferRun($Pipeline) {
    # Group inspected runs only. Copy indices preserve the order of parallel VM observations.
    $runs = [ordered]@{}
    foreach ($field in 'RunBreakdowns', 'Journeys', 'Copies') {
        $index = 0
        foreach ($row in $Pipeline.$field) {
            $key = "$($row.RunId)/$($row.Pipeline)"
            if (!$runs.Contains($key)) {
                $runs[$key] = @{
                    RunId    = $row.RunId
                    Pipeline = $row.Pipeline
                    Indices  = [Collections.Generic.List[int]]::new()
                }
            }
            if ($field -eq 'Copies') { $runs[$key].Indices.Add($index++) }
            else { $runs[$key][$field] = $row }
        }
    }
    foreach ($run in $Pipeline.ObservedRuns) {
        $key = "$($run.RunId)/$($run.Pipeline)"
        if ($runs.Contains($key)) {
            $runs[$key].Status = $run.Status
            $runs[$key].Start = $run.Start
            $runs[$key].Parent = $run
        }
    }
    $runs.Values
}

function Format-SHIRCopyDetail($Copy, $Window, $DailyCPUWarning) {
    $labels = @(
        if ($Copy.Activity) { $Copy.Activity } else { 'Copy activity' }
        if ($Copy.Role) { $Copy.Role }
        if ($Copy.Status) { $Copy.Status }
    )
    if ($Copy.RetryAttempt -gt 0) { $labels += "Retry $($Copy.RetryAttempt)" }
    if ($Copy.FailureType) { $labels += $Copy.FailureType }
    "<h3 class='activity'>$(Format-SHIRCell ($labels -join ' / '))</h3>"
    '<dl class="facts">'
    "<div><dt>Written</dt><dd>$(Format-SHIRSize $Copy.Bytes)</dd>"
    if ((Test-SHIRMeasurement $Copy.Bytes -Whole) -and $Copy.Bytes -ge 1000) {
        $exact = ([long]$Copy.Bytes).ToString('N0', [cultureinfo]::InvariantCulture)
        "<dd class='note'>$exact bytes</dd>"
    }
    '</div>'
    if (Test-SHIRMeasurement $Copy.FilesWritten -Whole) { "<div><dt>Files</dt><dd>$(Format-SHIRCell $Copy.FilesWritten)</dd></div>" }
    if (Test-SHIRMeasurement $Copy.Seconds) { "<div><dt>Copy</dt><dd>$(Format-SHIRCell $Copy.Seconds) s</dd></div>" }
    if (Test-SHIRMeasurement $Copy.QueueSeconds) { "<div><dt>Queue</dt><dd>$(Format-SHIRCell $Copy.QueueSeconds -Exact) s</dd></div>" }
    if (Test-SHIRMeasurement $Copy.KBps) { "<div><dt>Throughput</dt><dd>$(Format-SHIRCell $Copy.KBps) KB/s</dd></div>" }
    if ($Window) {
        "<div><dt>Paired VM minutes</dt><dd>$(Format-SHIRCell $Window.Matched) / $(Format-SHIRCell $Window.Minutes)</dd></div>"
        # Rounding a reading up to the threshold can contradict its label.
        if ($null -ne $Window.PeakCPU) { "<div><dt>Peak VM CPU</dt><dd>$(Format-SHIRCell $Window.PeakCPU -Exact)%</dd></div>" }
        if ($null -ne $Window.MinimumMB) { "<div><dt>Min VM memory</dt><dd>$(Format-SHIRCell $Window.MinimumMB -Exact) MiB</dd></div>" }
        # Custom standalone windows may use other thresholds. Only recheck labels
        # against the daily rule when the report declares its comparison profile.
        $label = $Window.Signal
        if ($label -isnot [string]) { $label = 'Unknown' }
        if ($null -ne $DailyCPUWarning) {
            if (!$DailyCPUWarning -or !$Window.Minutes -or $Window.Matched -ne $Window.Minutes -or
                !(Test-SHIRMeasurement $Window.PeakCPU) -or $Window.PeakCPU -gt 100 -or
                !(Test-SHIRMeasurement $Window.MinimumMB) -or
                !$label.Equals((Get-SHIRCopySignal $Window.PeakCPU $Window.MinimumMB $DailyCPUWarning))) {
                $label = 'Unknown'
            }
        }
        $signal = switch ($label) {
            'CPUAndMemory' { 'High CPU and low memory' }
            'HighCPU' { 'High CPU' }
            'LowMemory' { 'Low memory' }
            'NoThresholdCrossed' { 'Within thresholds' }
            default { 'Unknown' }
        }
        "<div><dt>VM signal</dt><dd>$signal</dd></div>"
    }
    '</dl>'
}

function Format-SHIRRunTiming($Timing, $Number, $Parent) {
    if (!$Timing) { return }
    if (!(Test-SHIRRunTiming $Timing $Parent)) {
        '<p class="note">Inconsistent activity timing.</p>'
        Format-SHIRTable "Run $Number activities" $Timing.Intervals ([ordered]@{Name='Activity'; Status='Status'})
        return
    }
    $metrics = @(
        if ($null -ne $Timing.Activities) { "Activities $(Format-SHIRCell $Timing.Activities)" }
        if ($null -ne $Timing.CoveredSeconds) { "$(Format-SHIRCell $Timing.CoveredSeconds) s covered" }
        if ($null -ne $Timing.UnobservedSeconds) { "$(Format-SHIRCell $Timing.UnobservedSeconds) s unobserved" }
        if ($Timing.Untimed) { "$(Format-SHIRCell $Timing.Untimed) untimed" }
    )
    if ($metrics) { "<p class='note'>Factory timing &middot; $($metrics -join ' &middot; ')</p>" }
    if ($Timing.Intervals) {
        Format-SHIRTable "Run $Number timed activities across all runtimes" $Timing.Intervals ([ordered]@{
                Name     = 'Activity'
                Status   = 'Status'
                StartUtc = 'Start UTC'
                Seconds  = 'Elapsed (s)'
            })
    }
}

function Get-SHIRWindowForCopy($Copies, $Windows, $Index, [switch]$RequireBounds) {
    # Windows use the original observation order, even after sorting for display.
    if (!$Windows -or $Windows.Count -ne $Copies.Count) { return }
    $copy = $Copies[$Index]
    $window = $Windows[$Index]
    if (!$window) { return }
    foreach ($key in 'RunId', 'Pipeline', 'Activity', 'QueueSeconds', 'KBps') {
        if (![object]::Equals($copy.$key, $window.$key)) { return }
    }
    # Older snapshots have no bounds. Preserve their run details only.
    $keys = if ($window -is [Collections.IDictionary]) { $window.psbase.Keys } else { $window.PSObject.Properties.Name }
    if ($RequireBounds -or $keys -contains 'StartUtc' -or $keys -contains 'EndUtc') {
        $from = ConvertTo-SHIRUtcDate $window.StartUtc
        $to = ConvertTo-SHIRUtcDate $window.EndUtc
        if (!$window.RunId -or !$window.Pipeline -or !$window.Activity -or
            $null -eq $from -or $to -le $from -or $from -ne (ConvertTo-SHIRUtcDate $copy.StartUtc) -or
            $to -ne (ConvertTo-SHIRUtcDate $copy.EndUtc)) { return }
        $minutes = [math]::Ceiling(($to - (Get-SHIRMinute $from)).TotalMinutes)
        if (!(Test-SHIRMeasurement $window.Minutes -Whole) -or $window.Minutes -ne $minutes -or
            !(Test-SHIRMeasurement $window.Matched -Whole) -or !$window.Matched -or $window.Matched -gt $minutes -or
            ($window.Matched -lt $minutes -and $window.Signal -cne 'Unknown') -or
            !(Test-SHIRMeasurement $window.PeakCPU) -or $window.PeakCPU -gt 100 -or
            !(Test-SHIRMeasurement $window.MinimumMB)) { return }
    }
    $window
}

function Format-SHIRRunDetail($Pipeline, $Windows, $Detailed, $DailyCPUWarning) {
    $runs = @(Get-SHIRTransferRun $Pipeline)
    if (!$runs) { return }
    if ($runs.Count -gt 5) { Format-SHIRDisclosure "Inspected runs ($($runs.Count))" $Detailed }
    $number = 0
    foreach ($run in $runs) {
        $number++
        $title = "Run $number"
        if ($run.Pipeline) { $title += " / $($run.Pipeline)" }
        if ($run.Status) { $title += " / $($run.Status)" }
        $stamp = Format-SHIRUtcStamp $run.Start 'yyyy-MM-dd HH:mm:ss'
        if ($stamp) { $title += " / $stamp UTC" }
        Format-SHIRDisclosure $title $Detailed
        if ($run.RunId) { "<p class='note'>Run ID <code>$(Format-SHIRCell $run.RunId)</code></p>" }
        $journey = $run.Journeys
        if ($journey) {
            $state = Format-SHIRCell $journey.State
            $label = Format-SHIRCell ($journey.State -creplace '([a-z])([A-Z])', '$1 $2')
            "<p>Delivery and archive &middot; <span title='$state'>$label</span></p>"
        }
        foreach ($index in $run.Indices) {
            $copy = $Pipeline.Copies[$index]
            $window = Get-SHIRWindowForCopy $Pipeline.Copies $Windows $index
            if ($Windows -and !$window) {
                '<p class="note">VM observations could not be matched to this copy.</p>'
            }
            Format-SHIRCopyDetail $copy $window $DailyCPUWarning
        }
        Format-SHIRRunTiming $run.RunBreakdowns $number $run.Parent
        '</details>'
    }
    if ($runs.Count -gt 5) { '</details>' }
}

function Format-SHIRTransferSection($Report, $Detailed) {
    $pipeline = $Report.Pipeline
    if ($Report.Requested.Pipeline -and !$pipeline) { '<p>Pipeline data unavailable for this window.</p>' }
    if ($pipeline.FactoryRuns -eq 0) { '<p>No factory runs updated during this window.</p>' }
    if ($pipeline.FactoryRuns -gt 0) {
        $facts = @(
            if ($null -ne $pipeline.FactoryCancelled) { "$(Format-SHIRCell $pipeline.FactoryCancelled) cancelled" }
            if ($null -ne $pipeline.FactoryInProgress) { "$(Format-SHIRCell $pipeline.FactoryInProgress) in progress" }
            if ($null -ne $pipeline.P95RunSeconds) { "P95 duration $(Format-SHIRCell $pipeline.P95RunSeconds) s" }
        )
        if ($facts) { "<p class='note'>Factory updates &middot; $($facts -join ' &middot; ')</p>" }
    }
    if ($pipeline.FailedCopies) { "<p class='warn'>Failed copies on this runtime &middot; $(Format-SHIRCell $pipeline.FailedCopies)</p>" }
    if ($pipeline.Incomplete) {
        "<p class='warn'>Partial activity data. Inspected $(Format-SHIRCell $pipeline.RunsInspected) runs, $(Format-SHIRCell $pipeline.RunsFailedToInspect) inaccessible, $(Format-SHIRCell $pipeline.RunsNotSelected) outside the limit.</p>"
    }
    $issues = $pipeline.InspectionErrors
    $reasons = if ($issues -is [Collections.IDictionary]) { $issues.psbase.Keys } else { $issues.PSObject.Properties.Name }
    foreach ($reason in $reasons) {
        "<p>$(Format-SHIRCell $reason) &middot; $(Format-SHIRCell $issues.$reason)</p>"
    }
    if ($pipeline.FailureDiagnostics) {
        Format-SHIRTable 'Failed factory activities (possible causes)' $pipeline.FailureDiagnostics ([ordered]@{
                Pipeline               = 'Pipeline'
                Activity               = 'Activity'
                Category               = 'Hint'
                Occurrences            = 'Failures'
                LastPipelineSuccessUtc = 'Last success UTC'
                NextCheck              = 'Next check'
            })
    }
    Format-SHIRTransferSummary $pipeline
    Format-SHIRCopyTimeline $pipeline $Report.CopyWindows $Detailed
    $dailyCPUWarning = $null
    if ($Report.CopyWindows -and $null -ne $Report.ComparisonProfile) {
        try { $dailyCPUWarning = (Get-SHIRGateLimit $Report).VM }
        catch { $dailyCPUWarning = 0 } # Invalid profile. Render the figures without a verdict.
    }
    Format-SHIRRunDetail $pipeline $Report.CopyWindows $Detailed $dailyCPUWarning
    $recovery = $Report.Recovery
    if ($recovery.Groups -or $recovery.RetryObservations -or $recovery.RunsWithoutGroup -or $recovery.CopiesWithoutAttempt) {
        Format-SHIRDisclosure 'Retry and recovery evidence' $Detailed
        if ($recovery.Groups) {
            Format-SHIRTable 'Observed rerun groups' $recovery.Groups ([ordered]@{
                    Pipeline     = 'Pipeline'
                    LastRun      = 'Last observed run'
                    ObservedRuns = 'Runs'
                    State        = 'Outcome'
                    SpanSeconds  = 'Span (s)'
                })
        }
        if ($recovery.RetryObservations) { "<p>Explicit retries &middot; $(Format-SHIRCell $recovery.RetryObservations.Count)</p>" }
        if ($recovery.RunsWithoutGroup) { "<p>Runs without group metadata &middot; $(Format-SHIRCell $recovery.RunsWithoutGroup)</p>" }
        if ($recovery.CopiesWithoutAttempt) { "<p>Copies without attempt metadata &middot; $(Format-SHIRCell $recovery.CopiesWithoutAttempt)</p>" }
        '</details>'
    }
    if ($Report.Contention.Peak -gt 1 -or $Report.Contention.Skipped -or ($Detailed -and $Report.Contention.Peak)) {
        Format-SHIRTable 'Observed copy overlap' @($Report.Contention) ([ordered]@{
                Peak           = 'Peak copies'
                FirstPeakUtc   = 'First peak UTC'
                OverlapSeconds = 'Overlap (s)'
                QueueAtPeak    = 'Queue'
                VMCPUAtPeak    = 'VM CPU %'
                Skipped        = 'Skipped'
                Pipelines      = 'Pipelines at first peak'
            })
    }
    Format-SHIRTable 'Daily factory service levels (updates in UTC day)' $Report.ServiceLevels ([ordered]@{
            Pipeline = 'Pipeline'
            Expected = 'Minimum'
            Observed = 'Observed'
            State    = 'Outcome'
        })
}

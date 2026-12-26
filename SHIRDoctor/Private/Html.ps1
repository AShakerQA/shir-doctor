function Format-SHIRCell($value) {
    if ($null -eq $value -or "$value" -eq '') { return '&mdash;' }
    if ($value -is [double] -or $value -is [decimal]) { return $value.ToString('#,0.######', [cultureinfo]::InvariantCulture) }
    [Net.WebUtility]::HtmlEncode([string]$value)
}

function Format-SHIRQuantity($value, $unit) {
    if ($null -eq $value) { return '&mdash;' }
    $scale = switch ($unit) { 'GiB' { 1GB } 'MB/s' { 1000000 } 'MB' { 1000000 } }
    Format-SHIRCell (([double]$value / $scale).ToString('0.00', [cultureinfo]::InvariantCulture) + " $unit")
}

function Format-SHIRTable($title, $rows, $columns) {
    "<section><h2>$title</h2><div class='scroll' tabindex='0' role='region' aria-label='$title'><table><thead><tr>"
    foreach ($field in $columns.Keys) { "<th scope='col'>$($columns[$field])</th>" }
    '</tr></thead><tbody>'
    foreach ($row in $rows) {
        '<tr>'
        foreach ($field in $columns.Keys) { "<td>$(Format-SHIRCell $row.$field)</td>" }
        '</tr>'
    }
    '</tbody></table></div></section>'
}

function Format-SHIRDashboardHeader {
    param($Report)

    $assessment = $Report.Assessment
    $vm = $Report.VM
    $pipeline = $Report.Pipeline
    $gaps = $Report.Gaps ?? $assessment.Missing
    $tone = switch ($assessment.Health) { 'Healthy' { 'ok' } 'Critical' { 'bad' } default { 'warn' } }
    $coverage = if ($gaps -or $Report.Complete -eq $false) { 'Incomplete' } else { 'Complete' }
    $unit = if ($Report.Hours -eq 1) { 'hour' } else { 'hours' }
    "<header><small>SHIRDOCTOR / OPERATIONS</small><h1>$(Format-SHIRCell $Report.Runtime)</h1>$(Format-SHIRCell $Report.Hours) $unit ending $(Format-SHIRCell (([datetimeoffset]$Report.EndUtc).UtcDateTime.ToString('u')))</header>"
    "<div class='grid'><article>Runtime and VM<strong class='$tone'>$(Format-SHIRCell $assessment.Health)</strong></article><article>Evidence<strong>$coverage</strong></article>"
    if ($vm) { "<article>Peak VM CPU (%)<strong>$(Format-SHIRCell $(if ($null -ne $vm.PeakCPU) { [math]::Round([double]$vm.PeakCPU,2) }))</strong></article>" }
    if ($pipeline) { "<article>Factory failures<strong>$(Format-SHIRCell $pipeline.FactoryFailures) / $(Format-SHIRCell $pipeline.FactoryRuns)</strong></article>" }
    '</div>'
    if ($Report.Fleet) {
        Format-SHIRTable 'Fleet comparison (primary first)' $Report.Fleet ([ordered]@{
                Target       = 'Group / factory / runtime'
                Health       = 'Health'
                Status       = 'Evidence'
                Online       = 'Online'
                Availability = 'Observed %'
                PeakQueue    = 'Peak queue'
                VMCPU        = 'VM peak %'
                Copies       = 'Successful copies'
                Bytes        = 'Bytes written'
                Runs         = 'Factory runs'
                Failed       = 'Factory failures'
            })
        '<p>Factory totals repeat across runtimes. Gate and detailed checks apply to the primary runtime.</p>'
    }
    if ($Report.Components) {
        Format-SHIRTable "Components" @([pscustomobject]$Report.Components) ([ordered]@{
                Nodes     = "Nodes"
                VM        = "VM power"
                Telemetry = "Telemetry"
                Guest     = "Guest"
                Factory   = "Factory"
            })
    }
    if ($assessment.Critical -or $assessment.Warnings -or $assessment.Cautions -or $gaps) {
        '<section><h2>Review first</h2><ul>'
        foreach ($item in (@($assessment.Critical) + @($assessment.Warnings) + @($assessment.Cautions))) { if ($item) { "<li>$(Format-SHIRCell $item)</li>" } }
        foreach ($gap in $gaps) { "<li>Incomplete: $(Format-SHIRCell $gap)</li>" }
        '</ul></section>'
    }
    if ($Report.Findings) {
        Format-SHIRTable "Recommendations" $Report.Findings ([ordered]@{
                RuleId         = "Rule"
                Severity       = "Level"
                Title          = "Observation"
                Recommendation = "Next check"
            })
    }
}

function Format-SHIRHistorySection {
    param($Report)

    if ($Report.PolicyResults) {
        Format-SHIRTable 'Monitoring policy' $Report.PolicyResults ([ordered]@{
                Rule     = 'Check'
                Limit    = 'Limit'
                Observed = 'Observed'
                State    = 'Outcome'
            })
    }
    if ($Report.ServiceLevels) {
        Format-SHIRTable 'Daily factory service levels (updates in UTC day)' $Report.ServiceLevels ([ordered]@{
                Pipeline = 'Pipeline'
                Expected = 'Minimum'
                Observed = 'Observed'
                State    = 'Outcome'
            })
    }
    if ($Report.Dashboard) {
        $board = $Report.Dashboard
        Format-SHIRTable 'Daily changes (absolute differences)' $board.Changes ([ordered]@{
                Metric  = 'Signal'
                Current = 'Current'
                Day     = 'vs previous day'
                Week    = 'vs previous week'
            })
        '<details><summary>Daily evidence and hourly queue heatmap</summary>'
        Format-SHIRTable 'Comparable windows' $board.Rows ([ordered]@{
                StartUtc     = 'UTC start'
                Available    = 'Snapshot'
                CPU          = 'VM CPU %'
                Availability = 'Observed availability %'
                Success      = 'Factory success %'
                GiB          = 'GiB written'
                Rate         = 'MiB/s'
            })
        ConvertTo-SHIRHeatmap $board.Rows
        if ($board.Recurring) {
            Format-SHIRTable 'Recurring findings' $board.Recurring ([ordered]@{
                    Name  = 'Rule'
                    Count = 'Windows'
                })
        }
        '</details>'
    }
    if ($Report.Hourly) {
        '<h2 style="margin-top:24px">Runtime history</h2><div class="grid charts">'
        ConvertTo-SHIRChart @($Report.Hourly | Where-Object Name -EQ CpuPercentage) 'CPU (%)'
        ConvertTo-SHIRChart @($Report.Hourly | Where-Object Name -EQ AvailableMemory) 'Available memory (GiB)' 1GB
        ConvertTo-SHIRChart @($Report.Hourly | Where-Object Name -EQ QueueLength) 'Queue (tasks)'
        '</div><p>Hourly averages of accepted samples, scaled separately. Amber dashes mark missing hours. Check cautions before interpreting flat signals.</p>'
        '<details><summary>Hourly observations and coverage</summary>'
        Format-SHIRTable 'Runtime samples' $Report.Hourly ([ordered]@{
                Name     = 'Metric'
                StartUtc = 'Start UTC'
                Samples  = 'Minutes / 60'
                Mean     = 'Mean (memory in bytes)'
            })
        '</details>'
    }
}

function Format-SHIRDiagnosticSection {
    param($Report)

    if ($Report.CollectionErrors) {
        Format-SHIRTable 'Collection issues' $Report.CollectionErrors ([ordered]@{
                Metric = 'Signal'
                Code   = 'Reason'
            })
    }
    if ($Report.NodeWorkload) {
        Format-SHIRTable 'Node workload' $Report.NodeWorkload ([ordered]@{
                Node              = 'Node'
                VMName            = 'Mapped VM'
                JobSharePercent   = 'Job share now (%)'
                PeakCPU           = 'Peak CPU (%)'
                MinAvailableBytes = 'Min memory (bytes)'
                Verified          = 'Verified'
            })
    }
    if ($Report.CopyWindows) {
        Format-SHIRTable 'VM during copy activities (overlapping minutes)' $Report.CopyWindows ([ordered]@{
                Pipeline     = 'Pipeline'
                Activity     = 'Activity'
                RunId        = 'Run'
                Minutes      = 'Minutes'
                Matched      = 'Paired samples'
                PeakCPU      = 'Peak CPU %'
                MinimumMB    = 'Min available MiB'
                QueueSeconds = 'Queue s'
                KBps         = 'KB/s'
                Signal       = 'Observation'
            })
    }
    if ($Report.Dependencies) {
        '<details><summary>Factory dependency map</summary>'
        Format-SHIRTable 'Factory references' $Report.Dependencies.Edges ([ordered]@{
                Source   = 'From'
                Target   = 'References'
                Resolved = 'Static name'
            })
        foreach ($issue in $Report.Dependencies.Errors) { "<p>$(Format-SHIRCell $issue)</p>" }
        '</details>'
    }
    if ($Report.TransferAnomalies) {
        Format-SHIRTable 'Unusual daily copy medians' $Report.TransferAnomalies ([ordered]@{
                Pipeline  = 'Pipeline'
                Activity  = 'Activity'
                Role      = 'Role'
                Metric    = 'Metric'
                Days      = 'Days'
                Typical   = 'Typical'
                Current   = 'Current'
                Direction = 'Change'
            })
    }
    if ($Report.Outlook) {
        Format-SHIRTable 'Next day outlook (nominal 95% prediction interval)' $Report.Outlook ([ordered]@{
                Signal     = 'Signal'
                Days       = 'Days / 8'
                DailySlope = 'Change/day'
                Next       = 'Estimate'
                Low        = 'Lower'
                High       = 'Upper'
                State      = 'Assessment'
            })
    }
}

function Format-SHIRIncidentSection {
    param($Report)

    if ($Report.Timeline.Events -or $Report.Timeline.Errors) {
        '<details><summary>Incident timeline</summary>'
        Format-SHIRTable 'Observed events' $Report.Timeline.Events ([ordered]@{
                Utc     = 'UTC'
                Source  = 'Source'
                Event   = 'Event'
                Subject = 'Subject'
            })
        foreach ($issue in $Report.Timeline.Errors) { "<p>$(Format-SHIRCell $issue)</p>" }
        '</details>'
    }
    if ($Report.Drift.Changes) {
        Format-SHIRTable 'Changes since previous UTC window' $Report.Drift.Changes ([ordered]@{
                Setting  = 'Observation'
                Previous = 'Previous'
                Current  = 'Current'
            })
    }
    if ($Report.Recovery) {
        $recovery = $Report.Recovery
        '<details><summary>Retry and recovery evidence</summary>'
        "<p>Factory runs without group metadata: $(Format-SHIRCell $recovery.RunsWithoutGroup). Copies without attempt metadata: $(Format-SHIRCell $recovery.CopiesWithoutAttempt).</p>"
        if ($recovery.Groups) {
            Format-SHIRTable 'Observed rerun groups' $recovery.Groups ([ordered]@{
                    Pipeline     = 'Pipeline'
                    LastRun      = 'Last observed run'
                    ObservedRuns = 'Runs'
                    State        = 'Outcome'
                    SpanSeconds  = 'Span s'
                })
        }
        if ($recovery.RetryObservations) {
            Format-SHIRTable 'Explicit retry observations' $recovery.RetryObservations ([ordered]@{
                    Pipeline    = 'Pipeline'
                    Activity    = 'Activity'
                    RetryNumber = 'Retry'
                    Status      = 'Status'
                    Bytes       = 'Observed bytes'
                })
        }
        '</details>'
    }
    if ($Report.Contention) {
        Format-SHIRTable 'Observed copy overlap' @($Report.Contention) ([ordered]@{
                Peak           = 'Peak copies'
                FirstPeakUtc   = 'First peak UTC'
                OverlapSeconds = 'Overlap s'
                QueueAtPeak    = 'Queue'
                VMCPUAtPeak    = 'VM CPU %'
                Skipped        = 'Skipped'
                Pipelines      = 'Pipelines at first peak'
            })
    }
    if ($Report.Reliability) {
        Format-SHIRTable 'Reliability in this window' $Report.Reliability ([ordered]@{
                Signal     = 'Objective'
                Good       = 'Good'
                Total      = 'Count'
                Percent    = 'Observed %'
                Target     = 'Target %'
                State      = 'State'
                BudgetLeft = 'Budget left'
                Burn       = 'Burn ratio'
            })
    }
}

function Format-SHIRHostSection {
    param($Report)

    $vm = $Report.VM
    if ($Report.Coverage) {
        Format-SHIRTable 'Evidence coverage' $Report.Coverage ([ordered]@{
                Signal    = 'Signal'
                State     = 'Evidence'
                Purpose   = 'Purpose'
                NextCheck = 'Next check'
            })
    }
    if ($Report.Audit) {
        Format-SHIRTable 'Monitoring audit (advisory)' $Report.Audit ([ordered]@{
                Check  = 'Check'
                State  = 'State'
                Detail = 'Evidence'
            })
    }
    if ($Report.Availability) {
        Format-SHIRTable 'Observed node availability' @($Report.Availability) ([ordered]@{
                ObservedPercent    = 'Observed %'
                OnlineMinutes      = 'Online min'
                ZeroMinutes        = 'Zero min'
                MixedMinutes       = 'Mixed min'
                UnobservedMinutes  = 'Unknown min'
                Interruptions      = 'Zero periods'
                LongestZeroMinutes = 'Longest zero min'
            })
        if ($Report.Availability.Periods) {
            Format-SHIRTable 'Zero-node periods' $Report.Availability.Periods ([ordered]@{
                    StartUtc = 'Start UTC'
                    EndUtc   = 'End UTC (exclusive)'
                    Minutes  = 'Minutes'
                })
        }
    }
    if ($Report.Nodes) {
        Format-SHIRTable 'Current nodes' $Report.Nodes ([ordered]@{
                Name    = 'Node'
                Status  = 'Status'
                Version = 'Version'
                Jobs    = 'Jobs'
                Limit   = 'Limit'
            })
    }
    Format-SHIRTable 'Runtime observations' $Report.Assessment.Summary ([ordered]@{
            Name    = 'Metric'
            Samples = 'Minutes'
            Invalid = 'Rejected'
            Min     = 'Min'
            Mean    = 'Mean'
            Max     = 'Max'
        })
    if ($vm) {
        Format-SHIRTable 'Mapped VM' @($vm) ([ordered]@{
                Power      = 'Power now'
                AverageCPU = 'Avg CPU %'
                P95CPU     = 'P95 CPU %'
                PeakCPU    = 'Peak CPU %'
                CPUSamples = 'Minutes'
            })
        "<p>Minimum VM available memory: $(Format-SHIRQuantity $vm.AvailableMemory.MinBytes GiB) &middot; Minutes: $(Format-SHIRCell $vm.AvailableMemory.Samples)</p>"
        $io = foreach ($key in $vm.IO.Keys | Sort-Object) {
            [pscustomobject]@{
                Metric  = $key
                Bytes   = $vm.IO[$key].Bytes
                Samples = $vm.IO[$key].Samples
            }
        }
        Format-SHIRTable 'VM I/O' $io ([ordered]@{
                Metric  = 'Metric'
                Bytes   = 'Observed bytes'
                Samples = 'Minutes'
            })
    }
    if ($Report.Guest) {
        $guest = $Report.Guest
        "<p>Agent: $(Format-SHIRCell $guest.Agent) / Perf: $(Format-SHIRCell $guest.Sources.Perf) / InsightsMetrics: $(Format-SHIRCell $guest.Sources.InsightsMetrics)</p>"
        foreach ($source in $guest.QueryErrors.Keys) { "<p>$(Format-SHIRCell $source): $(Format-SHIRCell $guest.QueryErrors[$source])</p>" }
        Format-SHIRTable 'Guest counters' $Report.Guest.Counters ([ordered]@{
                Signal    = 'Signal'
                Source    = 'Source'
                Volume    = 'Volume'
                MinimumMB = 'Minimum MB'
                Samples   = 'Minutes'
            })
    }
}

function Format-SHIRTransferSection {
    param($Report)

    $pipeline = $Report.Pipeline
    if ($pipeline) {
        if ($pipeline.FailureDiagnostics) {
            Format-SHIRTable 'Failed factory activities (possible causes)' $pipeline.FailureDiagnostics ([ordered]@{
                    Pipeline               = 'Pipeline'
                    Activity               = 'Activity'
                    Category               = 'Hint'
                    Occurrences            = 'Failures'
                    LastPipelineSuccessUtc = 'Last pipeline success UTC'
                    NextCheck              = 'Next check'
                })
        }
        Format-SHIRTable 'Factory runs updated in window' @($pipeline) ([ordered]@{
                FactoryRuns       = 'Runs'
                FactorySucceeded  = 'Succeeded'
                FactoryFailures   = 'Failed'
                FactoryCancelled  = 'Cancelled'
                FactoryInProgress = 'Active'
                P95RunSeconds     = 'P95 seconds'
            })
        "<p>Inspected $(Format-SHIRCell $pipeline.RunsInspected) runs &middot; Inaccessible $(Format-SHIRCell $pipeline.RunsFailedToInspect) &middot; Outside limit $(Format-SHIRCell $pipeline.RunsNotSelected)</p>"
        foreach ($reason in $pipeline.InspectionErrors.Keys) { "<p>$(Format-SHIRCell $reason): $(Format-SHIRCell $pipeline.InspectionErrors[$reason])</p>" }
        "<p>Observed writes: $(Format-SHIRQuantity $pipeline.SuccessfulCopyBytes MB) across all successful copy stages. Weighted write rate: $(Format-SHIRQuantity $pipeline.WeightedBytesPerSecond MB/s). P95 is the maximum for fewer than 20 samples.</p>"
        Format-SHIRTable 'Successful transfers on this runtime' @($pipeline) ([ordered]@{
                SuccessfulCopies       = 'Copies'
                SuccessfulCopyBytes    = 'Bytes written'
                WeightedBytesPerSecond = 'Bytes/s'
                P95CopySeconds         = 'P95 seconds'
                P95QueueSeconds        = 'P95 queue seconds'
            })
        if ($pipeline.Journeys) {
            Format-SHIRTable 'Observed delivery and archive stages' $pipeline.Journeys ([ordered]@{
                    Pipeline      = 'Pipeline'
                    RunId         = 'Run'
                    State         = 'Outcome'
                    DeliveryBytes = 'Delivery bytes'
                    ArchiveBytes  = 'Archive bytes'
                    CombinedBytes = 'Both writes (bytes)'
                })
        }
        if ($pipeline.RoleTotals) {
            Format-SHIRTable 'Successful workload by role' $pipeline.RoleTotals ([ordered]@{
                    Role      = 'Role'
                    Copies    = 'Copies'
                    Bytes     = 'Bytes written'
                    WithBytes = 'Measured'
                })
        }
        if ($pipeline.RunBreakdowns) {
            Format-SHIRTable 'Observed factory run timing' $pipeline.RunBreakdowns ([ordered]@{
                    Pipeline          = 'Pipeline'
                    RunId             = 'Run'
                    Activities        = 'Activities'
                    Untimed           = 'Untimed'
                    CoveredSeconds    = 'Covered (s)'
                    UnobservedSeconds = 'Unobserved (s)'
                })
        }
        foreach ($run in $pipeline.RunBreakdowns) {
            if (!$run.Intervals) { continue }
            $max = [math]::Max(1.0, [double]$run.Longest.Seconds)
            "<details><summary>Activity durations &middot; $(Format-SHIRCell $run.Pipeline) / $(Format-SHIRCell $run.RunId)</summary>"
            foreach ($span in $run.Intervals) {
                $pct = [int](100 * $span.Seconds / $max)
                "<p>$(Format-SHIRCell $span.Name) &middot; $(Format-SHIRCell $span.Status) <meter aria-label='Duration relative to longest activity' value='$pct' max='100'></meter> $(Format-SHIRCell $span.Seconds) s</p>"
            }
            '</details>'
        }
        Format-SHIRTable 'Copies attributed to this runtime' $pipeline.Copies ([ordered]@{
                Pipeline     = 'Pipeline'
                Activity     = 'Activity'
                Role         = 'Role'
                Status       = 'Status'
                Bytes        = 'Bytes written'
                FilesWritten = 'Files written'
                KBps         = 'KB/s'
                Seconds      = 'Copy seconds'
                QueueSeconds = 'Queue seconds'
            })
    }
}

function Format-SHIRPlanningSection {
    param($Report)

    if ($Report.Capacity) {
        Format-SHIRTable 'Capacity' @($Report.Capacity) ([ordered]@{
                State          = 'Assessment'
                OnlineNodes    = 'Online nodes'
                AvailableSlots = 'Free slots now'
            })
        Format-SHIRTable 'Queued pressure' $Report.Capacity.Pressure ([ordered]@{
                Metric                       = 'Signal'
                MatchedMinutes               = 'Matched minutes'
                LongestQueuedPressureMinutes = 'Longest streak (minutes)'
            })
        foreach ($tip in $Report.Capacity.Recommendations) { "<p>$(Format-SHIRCell $tip)</p>" }
    }
    if ($Report.Plan) {
        Format-SHIRTable 'Planning review' @($Report.Plan) ([ordered]@{
                State                 = 'Pressure'
                VerifiedWindows       = 'Verified days'
                RequiredWindows       = 'Required'
                PressureDays          = 'Pressure days'
                Resilience            = 'Slot snapshot'
                SlotsAfterLargestLoss = 'Spare slots after largest loss'
            })
        if ($Report.Plan.EstimatedMonthlyCost) {
            Format-SHIRTable 'Monthly scenario (supplied rates only)' @($Report.Plan.EstimatedMonthlyCost) ([ordered]@{
                    Currency    = 'Currency'
                    Hours       = 'Hours'
                    Current     = 'Current'
                    Alternative = 'Alternative'
                    Difference  = 'Current minus alternative'
                })
        }
    }
    if ($Report.Trends) {
        Format-SHIRTable 'Daily comparisons' $Report.Trends ([ordered]@{
                Name          = 'Metric'
                Current       = 'Current'
                Days          = 'Prior days'
                Baseline      = 'Mean'
                ChangePercent = 'Change %'
                Median        = 'Median'
                Outlier       = 'Outlier'
                State         = 'State'
            })
    }
}

function ConvertTo-SHIRHtml {
    param($Report)
    $parts = @(
        @'
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
<title>SHIRDoctor | Daily operations</title><style>
*{box-sizing:border-box}
body{margin:0;background:#f2f5f8;color:#182f44;font:15px/1.5 system-ui,sans-serif}
main{max-width:1100px;margin:auto;padding:clamp(12px,3vw,36px)}
header{background:#112c42;color:white;border-radius:14px;padding:24px;overflow-wrap:anywhere}
small{letter-spacing:.12em;font-weight:700;color:#85e3cf}
h1{margin:8px 0;font-size:28px}
h2{font-size:17px;margin:0 0 12px}
section,article{background:white;padding:18px;border:1px solid #dce4eb;border-radius:12px;margin-top:16px;min-width:0}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(155px,1fr));gap:0 12px}
strong{display:block;font-size:21px;overflow-wrap:anywhere}
.ok{color:#00644a}
.warn{color:#995000}
.bad{color:#b91c1c}
.scroll{overflow:auto}
table{border-collapse:collapse;width:100%;font-variant-numeric:tabular-nums}
td,th{text-align:right;padding:9px;white-space:nowrap;border-bottom:1px solid #e1e8ed}
th{background:#edf3f7;font-size:13px}
td:first-child,th:first-child{text-align:left}
td:last-child{white-space:normal;max-width:450px}
footer{color:#465f72;padding:18px 0;font-size:13px}
@media print{main{padding:0}
.scroll{overflow:visible}
td,th{font-size:10px;padding:3px;white-space:normal}
section{break-inside:avoid}}
svg{width:100%;height:84px}
.axis{display:flex;justify-content:space-between;font-size:12px;color:#456}
.charts{grid-template-columns:repeat(auto-fit,minmax(min(255px,100%),1fr))}:focus-visible{outline:3px solid #0a5895;outline-offset:2px}
summary{cursor:pointer;color:#135272;font-weight:650;padding:14px 0}
details{margin:12px 0}
meter{width:min(300px,40vw)}
li{overflow-wrap:anywhere}
th{color:#24435e}
</style></head><body><main>
'@
        Format-SHIRDashboardHeader $Report
        Format-SHIRHistorySection $Report
        Format-SHIRDiagnosticSection $Report
        Format-SHIRIncidentSection $Report
        Format-SHIRHostSection $Report
        Format-SHIRTransferSection $Report
        Format-SHIRPlanningSection $Report
        '<footer>Runtime memory is in bytes. Pickup delay is in seconds. CPU peaks are one-minute averages. A dash means unavailable. Power and job counts are snapshots. Factory failures are independent of runtime health.</footer></main></body></html>'
    )
    $parts -join [Environment]::NewLine
}

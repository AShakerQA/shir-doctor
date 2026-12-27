# Only inspect known evidence records. Do not walk user metadata or dynamic
# maps (worker names, roles, threshold keys) as if they were schema fields.
$script:shirEvidenceFields = @{}
foreach ($field in @'
Schema ModuleVersion Target Runtime StartUtc EndUtc Hours Requested Nodes VM Assessment Pipeline Guest Gaps Complete PolicyResults
Capacity Trends NodeWorkload PolicyThresholds ComparisonProfile VMName VMResourceGroup CollectionErrors Timeline Hourly Availability
Reliability Policy History Health Critical Warnings Cautions Missing VMConflict Summary Name Status JobError Jobs Limit Version
Code Metric Invalid Conflicts Verified Definition Samples Min Mean Max ErrorCode Points OnlineMinutes ZeroMinutes MixedMinutes
UnobservedMinutes ObservedPercent Periods Interruptions LongestZeroMinutes Signal Good Total Percent State BudgetLeft Burn
RunId Start End GroupId IsLatest Intervals Activities Untimed CoveredSeconds UnobservedSeconds Seconds Type Longest
Node Metrics MinAvailableBytes JobSharePercent P95CPU MeanBytes MinBytes Counters Sources QueryErrors GuestViolations
PeakCPU AverageCPU CPUSamples Power AvailableMemory IO Bytes Errors Pressure MatchedMinutes LongestQueuedPressureMinutes
OnlineNodes AvailableSlots SustainedMinutes Plan SlotsAfterLargestLoss Resilience Rule Observed Volume MinimumMB Minutes
'@ -split '\s+') { $script:shirEvidenceFields[$field] = $field }

function Test-SHIRSignalIdentity($Day, $Name) {
    if ($Day.InvalidSignalEnvelope -or !(Test-SHIRFieldSpelling $Day $script:shirEvidenceFields) -or
        !(Test-SHIRFieldSpelling $Day.Assessment $script:shirEvidenceFields)) { return $false }
    foreach ($issue in $Day.CollectionErrors) {
        if (!(Test-SHIRFieldSpelling $issue $script:shirEvidenceFields)) { return $false }
        if ($issue.Code -eq 'InvalidMetricIdentity' -and (!$issue.Metric -or $issue.Metric -eq $Name)) { return $false }
    }
    $found = $false
    foreach ($row in $Day.Assessment.Summary) {
        if ($row.Name -ne $Name) { continue }
        if ($found -or (Test-SHIREvidenceConflict $row)) { return $false }
        $found = $true
    }
    return $true
}

function Test-SHIRReportSpelling($Report) {
    foreach ($item in $Report, $Report.Assessment, $Report.Requested, $Report.Availability, $Report.VM,
        $Report.Timeline, $Report.Capacity, $Report.Plan, $Report.Guest, $Report.VM.AvailableMemory) {
        if ($null -ne $item -and !(Test-SHIRFieldSpelling $item $script:shirEvidenceFields)) { return $false }
    }
    foreach ($worker in $Report.NodeWorkload) {
        if ($worker.VM -and !(Test-SHIRFieldSpelling $worker.VM $script:shirEvidenceFields)) { return $false }
    }
    foreach ($group in $Report.Assessment.Summary, $Report.CollectionErrors, $Report.VM.CollectionErrors,
        $Report.GuestViolations, $Report.Guest.Counters, $Report.Nodes, $Report.NodeWorkload, $Report.Hourly, $Report.Reliability, $Report.PolicyResults,
        $Report.Availability.Periods, $Report.Capacity.Pressure) {
        foreach ($item in $group) {
            if (!(Test-SHIRFieldSpelling $item $script:shirEvidenceFields)) { return $false }
        }
    }
    return $true
}

function ConvertTo-SHIRMarkdown {
    param($Report)

    $assessment = $Report.Assessment
    "## SHIR $($Report.Runtime) - $($assessment.Health)"
    "Last $($Report.Hours) hours ending $(([datetime]$Report.EndUtc).ToString('o'))"
    if ($Report.VM) { "VM power $($Report.VM.Power), peak minute-average CPU $($Report.VM.PeakCPU)% ($($Report.VM.CPUSamples) samples)" }
    foreach ($key in $Report.VM.IO.Keys | Sort-Object) {
        "- $key = $($Report.VM.IO[$key].Bytes) bytes ($($Report.VM.IO[$key].Samples) samples)"
    }
    foreach ($node in $Report.Nodes) { "- Node status $($node.Status), current jobs $($node.Jobs) of $($node.Limit)" }
    foreach ($item in ($assessment.Critical + $assessment.Warnings)) { "- $item" }
    foreach ($issue in $Report.CollectionErrors) { "- $($issue.Metric) collection: $($issue.Code)" }
    foreach ($note in $assessment.Cautions) { "- Check: $note" }
    foreach ($item in ($Report.Gaps ?? $assessment.Missing)) { "- Insufficient data for $item" }
    ''
    '| Metric | Samples | Min | Mean | Max |'
    '|---|---:|---:|---:|---:|'
    foreach ($m in $assessment.Summary) { "| $($m.Name) | $($m.Samples) | $($m.Min) | $($m.Mean) | $($m.Max) |" }
    if ($Report.Schema -eq 2) {
        ''
        "Evidence complete: $($Report.Complete)"
        if ($Report.Fleet) {
            "### Fleet comparison"
            foreach ($entry in $Report.Fleet) { "- $($entry.Target) $($entry.Health) / $($entry.Status)" }
        }
        foreach ($check in $Report.PolicyResults) { "- Policy $($check.Rule) $($check.State)" }
        if ($Report.Availability) { "- Observed zero-node minutes $($Report.Availability.ZeroMinutes), unobserved $($Report.Availability.UnobservedMinutes)" }
        foreach ($finding in $Report.Findings) { "- $($finding.RuleId) [$($finding.Severity)] $($finding.Title). $($finding.Recommendation)" }
        if ($Report.VM) {
            "- Mean CPU (%): $($Report.VM.AverageCPU), P95 (%): $($Report.VM.P95CPU)"
            "- Minimum VM memory (bytes): $($Report.VM.AvailableMemory.MinBytes)"
        }
        if ($Report.Pipeline) {
            $p = $Report.Pipeline
            "### Factory activity"
            "- Updated: $($p.FactoryRuns), succeeded: $($p.FactorySucceeded), failed: $($p.FactoryFailures), cancelled: $($p.FactoryCancelled), active: $($p.FactoryInProgress)"
            "- Inspected: $($p.RunsInspected), inaccessible: $($p.RunsFailedToInspect), outside limit: $($p.RunsNotSelected)"
            "- Successful runtime copies: $($p.SuccessfulCopies), observed bytes written: $($p.SuccessfulCopyBytes)"
        }
        foreach ($row in $Report.Guest.Counters) { "- Guest $($row.Signal) minimum MB: $($row.MinimumMB), minutes: $($row.Samples)" }
        if ($Report.Capacity) {
            "### Capacity: $($Report.Capacity.State)"
            foreach ($tip in $Report.Capacity.Recommendations) { "- $tip" }
        }
        foreach ($trend in $Report.Trends) { "- $($trend.Name): $($trend.State) ($($trend.Days) historical days)" }
    }
}

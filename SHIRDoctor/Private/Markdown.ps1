function Format-SHIRMarkdownText([string]$Text) {
    $line = $Text -replace '[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]', ' '
    [Net.WebUtility]::HtmlEncode($line) -replace '[\[\]`|]', { "&#$([int][char]$_.Value);" }
}

function ConvertTo-SHIRMarkdown {
    param($Report)

    $assessment = $Report.Assessment
    "## SHIR $(Format-SHIRMarkdownText $Report.Runtime) - $($assessment.Health)"
    $end = ConvertTo-SHIRUtcDate $Report.EndUtc
    if ($end) { "Last $($Report.Hours) hours ending $($end.ToString('o'))" }
    if ($Report.VM) { "VM power $(Format-SHIRMarkdownText $Report.VM.Power), peak minute-average CPU $($Report.VM.PeakCPU)% ($($Report.VM.CPUSamples) samples)" }
    foreach ($key in Get-SHIRFieldName $Report.VM.IO | Sort-Object) {
        "- $(Format-SHIRMarkdownText $key) = $(Format-SHIRMarkdownText $Report.VM.IO.$key.Bytes) bytes ($(Format-SHIRMarkdownText $Report.VM.IO.$key.Samples) samples)"
    }
    foreach ($node in $Report.Nodes) { "- Node status $(Format-SHIRMarkdownText $node.Status), current jobs $($node.Jobs) of $($node.Limit)" }
    foreach ($item in ($assessment.Critical + $assessment.Warnings)) { "- $(Format-SHIRMarkdownText $item)" }
    foreach ($issue in $Report.CollectionErrors) { "- $(Format-SHIRMarkdownText $issue.Metric) collection: $(Format-SHIRMarkdownText $issue.Code)" }
    foreach ($note in $assessment.Cautions) { "- Check: $(Format-SHIRMarkdownText $note)" }
    foreach ($item in ($Report.Gaps ?? $assessment.Missing)) { "- Insufficient data for $(Format-SHIRMarkdownText $item)" }
    ''
    '| Metric | Samples | Min | Mean | Max |'
    '|---|---:|---:|---:|---:|'
    foreach ($m in $assessment.Summary) { "| $(Format-SHIRMarkdownText $m.Name) | $($m.Samples) | $($m.Min) | $($m.Mean) | $($m.Max) |" }
    if ($Report.Schema -eq 2) {
        ''
        "Evidence complete: $($Report.Complete)"
        if ($Report.Fleet) {
            "### Fleet comparison"
            foreach ($entry in $Report.Fleet) { "- $(Format-SHIRMarkdownText $entry.Target) $($entry.Health) / $($entry.Status)" }
        }
        foreach ($check in $Report.PolicyResults) { "- Policy $($check.Rule) $($check.State)" }
        if ($Report.Availability -and (Test-SHIRAvailabilityBreakdown $Report)) { "- Observed zero-node minutes $($Report.Availability.ZeroMinutes), unobserved $($Report.Availability.UnobservedMinutes)" }
        foreach ($finding in Get-SHIRSupportedFinding $Report) { "- $($finding.RuleId) [$($finding.Severity)] $($finding.Title). $($finding.Recommendation)" }
        if ($Report.VM) {
            "- Mean CPU (%): $($Report.VM.AverageCPU), P95 (%): $($Report.VM.P95CPU)"
            "- Minimum VM memory (bytes): $($Report.VM.AvailableMemory.MinBytes)"
        }
        if ($Report.Pipeline) {
            $p = $Report.Pipeline
            "### Factory activity"
            "- Updated: $($p.FactoryRuns), succeeded: $($p.FactorySucceeded), failed: $($p.FactoryFailures), cancelled: $($p.FactoryCancelled), active: $($p.FactoryInProgress)"
            "- Inspected: $($p.RunsInspected), inaccessible: $($p.RunsFailedToInspect), outside limit: $($p.RunsNotSelected)"
            if (Test-SHIRWriteTotal $p) {
                "- Successful runtime copies: $($p.SuccessfulCopies), observed bytes written: $($p.SuccessfulCopyBytes)"
            }
            else { '- Inconsistent write totals' }
        }
        foreach ($row in $Report.Guest.Counters) { "- Guest $(Format-SHIRMarkdownText $row.Signal) minimum MB: $($row.MinimumMB), minutes: $($row.Samples)" }
        if ($Report.Capacity) {
            $verified = Test-SHIRPressureEvidence $Report
            $state = if ($verified) { $Report.Capacity.State } else { 'Unknown' }
            "### Capacity: $state"
            $slots = Get-SHIRSlotSummary $Report
            foreach ($tip in Get-SHIRCapacityRecommendation $Report $slots $verified) { "- $(Format-SHIRMarkdownText $tip)" }
        }
        foreach ($trend in $Report.Trends) { "- $(Format-SHIRMarkdownText $trend.Name): $($trend.State) ($($trend.Days) historical days)" }
    }
}

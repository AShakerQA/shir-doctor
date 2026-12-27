function Get-SHIRReviewItem($Report, $Gaps) {
    $items = [ordered]@{}
    $rank = @{Critical = 1; Warning = 2; Advisory = 3}
    function Add-ReviewItem($Level, $Title, $Action) {
        if (!$Title) { return }
        if ($Level -notin $rank.Keys) { $Level = 'Warning' }
        $existing = $items[$Title]
        if (!$existing -or $rank[$Level] -lt $existing.Rank) {
            $items[$Title] = [pscustomobject]@{Level = $Level; Title = $Title; Action = $Action; Rank = $rank[$Level]}
        }
    }

    $assessment = $Report.Assessment
    $findings = @(Get-SHIRSupportedFinding $Report)
    $rules = @{}
    foreach ($finding in $findings) { $rules[[string]$finding.RuleId] = $finding }
    $critical = @($assessment.Critical | Select-Object -Unique)
    if ($critical) {
        Add-ReviewItem Critical ($critical -join ' / ') 'Confirm node and VM availability and follow the incident procedure.'
    }

    # Breaches block the gate even at Critical severity. Rank them first among warnings.
    if ($Report.PolicyResults.State -contains 'Breach') {
        Add-ReviewItem Warning 'Monitoring policy breached' 'Compare observed values with the configured limits in the policy table.'
    }

    # Group related observations without assuming that the underlying cause is known.
    $telemetry = @{
        SHIR001 = 'Constant runtime CPU. Compare with VM telemetry.'
        SHIR003 = 'Constant runtime CPU exceeds the observed VM peak.'
        SHIR002 = 'Available memory is zero or negative; verify runtime telemetry'
    }
    $messages = @($assessment.Warnings) + @($assessment.Cautions)
    $flat = $rules['SHIR001'] -or $messages -contains $telemetry.SHIR001
    $mismatch = $rules['SHIR003'] -or $messages -contains $telemetry.SHIR003
    $rejected = $rules['SHIR002'] -or $messages -contains $telemetry.SHIR002
    if ($flat -or $mismatch -or $rejected) {
        $title = if ($rejected -and ($flat -or $mismatch)) { 'Flat runtime CPU and rejected memory readings' }
        elseif ($rejected) { 'Rejected runtime memory readings' }
        elseif ($mismatch) { 'Flat runtime CPU above the VM peak' }
        else { 'Flat runtime CPU' }
        $check = 'Check host performance counters and the Integration Runtime event log.'
        if ($rejected) { $check += ' Verify service access to the counters.' }
        if ($mismatch) { $check += ' Confirm the VM mapping and time window before sizing.' }
        Add-ReviewItem Warning $title $check
    }
    $otherGaps = @($Gaps | Where-Object { !$rejected -or $_ -notin 'AvailableMemory', 'AvailableMemory validity' })
    if ($otherGaps -or (!$Gaps -and ($rules['DATA001'] -or $Report.Complete -eq $false))) {
        $title = if ($otherGaps.Count -eq 1) { "Incomplete: $($otherGaps[0])" } else { 'Incomplete evidence' }
        $advice = $rules['DATA001'].Recommendation ?? 'Review collection issues and run Test-SHIRPrerequisite.'
        Add-ReviewItem Warning $title $advice
    }

    $cpu = $Report.Capacity.Pressure | Where-Object Metric -EQ CpuPercentage
    $queuedCPU = $rules['SHIR005'] -and $Report.Capacity.SustainedMinutes -gt 0 -and
        $cpu.LongestQueuedPressureMinutes -ge $Report.Capacity.SustainedMinutes
    foreach ($finding in $findings) {
        $grouped = $finding.RuleId -in $telemetry.Keys -or $finding.RuleId -eq 'DATA001'
        if ($grouped -and $finding.Severity -ne 'Critical') { continue }
        if ($finding.RuleId -eq 'OPS001' -and $critical) { continue }
        $title = if ($queuedCPU -and $finding.RuleId -eq 'SHIR005') {
            "High runtime CPU with queued work for $($cpu.LongestQueuedPressureMinutes) consecutive minutes"
        } else { $finding.Title }
        Add-ReviewItem $finding.Severity $title $finding.Recommendation
    }
    foreach ($message in $messages) {
        if ($message -in $telemetry.Values -or ($queuedCPU -and $message -eq 'CPU threshold reached')) { continue }
        Add-ReviewItem Warning $message 'Check the affected signal and its threshold in the reporting window.'
    }

    if ($Report.Pipeline.FactoryFailures -gt 0 -and !$rules['ADF001']) {
        Add-ReviewItem Warning 'Failed factory runs' 'Review failures in ADF Studio and confirm which runtime was used.'
    }
    if ($Report.ServiceLevels | Where-Object { $_.State -notin 'Met', 'Unknown' }) {
        Add-ReviewItem Warning 'Daily service level missed' 'Check the schedule and observed pipeline runs in ADF Studio.'
    }
    if ($Report.Reliability | Where-Object {
            $_.State -eq 'Missed' -and ($_.Signal -ne 'NodeAvailability' -or (Test-SHIRAvailabilityBreakdown $Report))
        }) {
        Add-ReviewItem Warning 'Reliability target missed' 'Compare observed success and availability with the configured objectives.'
    }
    if ($Report.TransferAnomalies) {
        Add-ReviewItem Advisory 'Unusual transfer measurements' 'Compare the affected stages with their usual volume, queue and copy times.'
    }
    $items.psbase.Values | Sort-Object Rank -Stable
}

function Get-SHIRReportGap($Report) {
    ($Report.Gaps + $Report.Assessment.Missing) | Where-Object { $_ } | Select-Object -Unique
}

# Use the same bounded, encoded text in the dashboard and the email body.
function Format-SHIRBriefHtml($Brief) {
    if (!$Brief) { return }
    $confidence = Format-SHIRBoundedText $Brief.Confidence 16
    if ($Brief.Comparison -cne 'Comparable') {
        return "<p><strong>Evidence confidence</strong> $confidence &middot; Previous day unavailable or not comparable.</p>"
    }
    "<p><strong>Evidence confidence</strong> $confidence &middot; Compared with the preceding 24 hours</p>"
    $groups = @(foreach ($name in 'New', 'Recurring', 'Resolved') {
        if ($Brief.$name) { "<strong>$name</strong> $(Format-SHIRBoundedText ($Brief.$name -join ', ') 140)" }
    })
    if ($groups) {
        "<p>$($groups -join ' &middot; ')<br><small>Resolved means the rule was no longer observed. Confirm recovery separately.</small></p>"
    } else { '<p>No comparable rules triggered on either day.</p>' }
    if ($Brief.Changes) { "<p>$(Format-SHIRBoundedText ($Brief.Changes -join ' / ') 440)</p>" }
}

function Format-SHIRAttention($Report, $Detailed) {
    $gaps = @(Get-SHIRReportGap $Report)
    $items = @(Get-SHIRReviewItem $Report $gaps)
    Format-SHIRBriefHtml $Report.Brief
    if (!$items) { return }

    for ($index = 0; $index -lt $items.Count; $index++) {
        if ($index -eq 3) { Format-SHIRDisclosure "More findings ($($items.Count - 3))" $Detailed }
        $item = $items[$index]
        $tone = switch ($item.Level) { Critical { 'bad' } Advisory { 'info' } default { 'warn' } }
        "<div class='finding'><span class='badge $tone'>$(Format-SHIRCell $item.Level)</span>"
        "<div><h3>$(Format-SHIRCell $item.Title)</h3><p>$(Format-SHIRCell $item.Action)</p></div></div>"
    }
    if ($items.Count -gt 3) { '</details>' }
    $findings = @(Get-SHIRSupportedFinding $Report)
    if ($findings -or $gaps.Count -gt 1) {
        Format-SHIRDisclosure 'Diagnostic evidence' $Detailed
        '<ul>'
        foreach ($finding in $findings) {
            $evidence = $finding.Evidence
            $detail = switch ($finding.RuleId) {
                'SHIR001' { "Runtime CPU stayed at $(Format-SHIRCell $evidence.Percent -Exact)% for $(Format-SHIRCell $evidence.Minutes) minutes" }
                'SHIR002' { "$(Format-SHIRCell $evidence.Rejected) rejected memory samples" }
                'SHIR003' { "Runtime $(Format-SHIRCell $evidence.Runtime -Exact)% vs VM peak $(Format-SHIRCell $evidence.VM -Exact)%" }
                'DATA001' { "Incomplete: $(Format-SHIRCell ($gaps -join ', '))" }
                default { Format-SHIRCell $finding.Title }
            }
            "<li><code>$(Format-SHIRCell $finding.RuleId)</code> $detail</li>"
        }
        if ($gaps.Count -gt 1 -and $Report.Findings.RuleId -notcontains 'DATA001') {
            "<li>Incomplete: $(Format-SHIRCell ($gaps -join ', '))</li>"
        }
        '</ul></details>'
    }
}

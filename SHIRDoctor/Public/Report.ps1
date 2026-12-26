function Test-SHIRHealth {
    <#
    .SYNOPSIS
    Assess a runtime using observations supplied by the caller.
    .EXAMPLE
    Test-SHIRHealth -Metrics $metrics -Nodes $nodes
    #>
    param([array]$Metrics, [array]$Nodes, [ValidateRange(1, 100)][int]$CPUWarning = 85,
        [ValidateRange(1, 100000)][int]$QueueWarning = 10, [int]$ExpectedSamples = 1, $VM,
        [ValidateRange(1, 100)][int]$VMCPUWarning = 85, $WindowStart, $WindowEnd)
    $missing = @()
    $warnings = @()
    $critical = @()
    $summary = foreach ($key in 'CpuPercentage', 'AvailableMemory', 'AvailableNodeNumber', 'QueueLength', 'AverageTaskPickupDelay') {
        $points = @($Metrics | Where-Object Name -EQ $key | ForEach-Object { $_.Points })
        $series = Get-SHIRValidatedSeries $key $points $WindowStart $WindowEnd -Snapshot:(!$WindowEnd -and $points.Count -eq 1)
        $values = @($series.Minutes.Values)
        if ($series.Invalid) { $missing += "$key validity" }
        if ($values.Count -lt $ExpectedSamples) { $missing += $key }
        $stats = $values | Measure-Object -Maximum -Minimum -Average
        if ($key -eq 'AvailableNodeNumber' -and $values.Count -and $stats.Minimum -lt 1) { $critical += 'No available nodes observed' }
        if ($series.NonPositiveMemory) {
            $warnings += 'Available memory is zero or negative; verify runtime telemetry'
        }
        if ($key -eq 'CpuPercentage' -and $stats.Maximum -ge $CPUWarning) { $warnings += 'CPU threshold reached' }
        if ($key -eq 'QueueLength' -and $stats.Maximum -ge $QueueWarning) { $warnings += 'Queue threshold reached' }
        [pscustomobject]@{Name = $key; Invalid = $series.Invalid; Definition = "minute-v1"; Verified = (!$series.Invalid -and $values.Count -ge $ExpectedSamples); Samples = $values.Count; Min = $stats.Minimum; Mean = $stats.Average; Max = $stats.Maximum }
    }
    $cautions = @()
    $cpu = $summary[0]
    if ($cpu.Samples -ge 60 -and $cpu.Min -eq $cpu.Max) {
        $cpu.Verified = $false
        $cautions += 'Constant runtime CPU. Compare with VM telemetry.'
        if (@($Nodes).Count -le 1 -and $null -ne $VM.PeakCPU -and $VM.PeakCPU -lt $cpu.Min) {
            $cautions += 'Constant runtime CPU exceeds the observed VM peak.'
        }
    }
    if (!$Nodes) { $missing += 'Nodes' }
    foreach ($node in $Nodes) {
        if ($node.Status -eq 'Offline') { $critical += 'Offline node' }
        elseif (!$node.Status) { $missing += 'Node status' }
        elseif ($node.Status -ne 'Online') { $warnings += 'Degraded node' }
        if ($null -eq $node.Jobs -or !$node.Limit) { $missing += 'Job snapshot' }
    }
    if ($VM) {
        foreach ($errorItem in $VM.CollectionErrors) { if ($errorItem.Metric -ne 'Available Memory Bytes') { $missing += $errorItem.Metric } }
        foreach ($key in 'Disk Read Bytes', 'Disk Write Bytes', 'Network In Total', 'Network Out Total') {
            if ($null -eq $VM.IO -or $null -eq $VM.IO[$key] -or $VM.IO[$key].Samples -lt $ExpectedSamples) { $missing += $key }
        }
        if (!$VM.Power -or $null -eq $VM.PeakCPU) { $missing += 'VM' }
        if ($null -eq $VM.CPUSamples -or $VM.CPUSamples -lt $ExpectedSamples) { $missing += 'VM CPU' }
        if ($null -ne $VM.PeakCPU -and $VM.PeakCPU -ge $VMCPUWarning) { $warnings += 'VM CPU threshold reached' }
        if ($VM.Power -and $VM.Power -ne 'PowerState/running') { $critical += 'VM not running' }
    }
    $state = if ($critical) { 'Critical' } elseif ($warnings) { 'Warning' } elseif ($missing) { 'Unknown' } else { 'Healthy' }
    [pscustomobject]@{Health = $state; Cautions = $cautions; Critical = $critical; Warnings = $warnings; Missing = $missing; Summary = @($summary) }
}

function Invoke-SHIRHealthReport {
    <#
    .SYNOPSIS
    Collect and assess a single SHIR and an optional Azure VM.
    .EXAMPLE
    Invoke-SHIRHealthReport rg-demo adf-demo ir-demo -VMName vm-demo
    #>
    param([Parameter(Mandatory)][string]$ResourceGroupName, [Parameter(Mandatory)][string]$DataFactoryName,
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9-]+$')][string]$IntegrationRuntimeName,
        [ValidateRange(1, 168)][int]$LookbackHours = 24, [string]$VMName, [string]$VMResourceGroup = $ResourceGroupName,
        $Context = (Get-AzContext), [int]$CPUWarning = 85, [int]$QueueWarning = 10,
        [ValidateRange(1, 100)][int]$VMCPUWarning = 85, [datetime]$EndUtc = [datetime]::UtcNow, [switch]$IncludeCapacityAnalysis,[hashtable]$MinuteCache)
    $end = Get-SHIRMinute $EndUtc
    $target = @{ResourceGroupName = $ResourceGroupName; DataFactoryName = $DataFactoryName; IntegrationRuntimeName = $IntegrationRuntimeName; Context = $Context }
    $nodeErrors = @()
    try { $nodes = @(Get-SHIRNode @target) } catch { $nodes = @(); $nodeErrors += @{Metric="Nodes";Code=(Get-SHIRFailureCode $_)} }
    $metrics = @(Get-SHIRMetric @target -LookbackHours $LookbackHours -End $end)
    $errors = @(foreach ($metric in $metrics) {
        if ($metric.ErrorCode) { [pscustomobject]@{Metric=$metric.Name;Code=$metric.ErrorCode} }
    })
    $errors += $nodeErrors
    foreach ($code in @($nodes.JobError | Where-Object { $_ } | Sort-Object -Unique)) { $errors += @{Metric="Job snapshot";Code=$code} }
    $vm = $null
    if ($VMName) {
        try { $vm = Get-SHIRVMHealth $VMResourceGroup $VMName $LookbackHours $Context $end -MinuteCache $MinuteCache }
        catch { $vm = [pscustomobject]@{Power = $null; PeakCPU = $null; CollectionErrors=@(@{Metric="VM"; Code=(Get-SHIRFailureCode $_)}) } }
    }
    if ($vm.CollectionErrors) { $errors += $vm.CollectionErrors }
    $result = Test-SHIRHealth -Nodes $nodes -Metrics $metrics -VM $vm -CPUWarning $CPUWarning -VMCPUWarning $VMCPUWarning -QueueWarning $QueueWarning -WindowStart $end.AddHours(-$LookbackHours) -WindowEnd $end -ExpectedSamples ([math]::Ceiling(0.95 * 60 * $LookbackHours))
    $report = [pscustomobject]@{Schema = 1; CollectionErrors=$errors; Target = "$($Context.Subscription.Id)/$ResourceGroupName/$DataFactoryName"; Runtime = $IntegrationRuntimeName; EndUtc = $end; Hours = $LookbackHours; Nodes = $nodes; VM = $vm; Assessment = $result }
    if ($null -ne $MinuteCache) {
        $queuePoints=@($metrics | Where-Object Name -EQ QueueLength | ForEach-Object { $_.Points })
        $MinuteCache['QueueLength']=(Get-SHIRValidatedSeries QueueLength $queuePoints $end.AddHours(-$LookbackHours) $end).Minutes
    }
    $report | Add-Member -NotePropertyName Availability -NotePropertyValue (Get-SHIRAvailability $metrics $end $LookbackHours)
    $report | Add-Member -NotePropertyName Hourly -NotePropertyValue @(Get-SHIRHourlySeries $metrics $end $LookbackHours)
    if ($IncludeCapacityAnalysis) {
        $report | Add-Member -NotePropertyName Capacity -NotePropertyValue (Get-SHIRCapacity $report $metrics -CPUWarning $CPUWarning)
    }
    $report
}

function Export-SHIRReport {
    <#
    .SYNOPSIS
    Write a report to a caller-selected file.
    .EXAMPLE
    Export-SHIRReport -Report $report -Path report.md -Format Markdown
    #>
    param([Parameter(Mandatory)]$Report, [Parameter(Mandatory)][string]$Path, [ValidateSet('Json', 'Markdown', 'Html')]$Format = 'Json', [switch]$RedactIdentifiers)
    $a = $Report.Assessment
    $body = if ($RedactIdentifiers) { ConvertTo-SHIRRedactedSummary $Report $Format }
    elseif ($Format -eq 'Json') { $Report | ConvertTo-Json -Depth 16 }
    elseif ($Format -eq 'Html') {
        ConvertTo-SHIRHtml $Report
    }
    else {
        "## SHIR $($Report.Runtime) - $($a.Health)"
        "Last $($Report.Hours) hours ending $(([datetime]$Report.EndUtc).ToString('o'))"
        if ($Report.VM) { "VM power $($Report.VM.Power), peak minute-average CPU $($Report.VM.PeakCPU)% ($($Report.VM.CPUSamples) samples)" }
        foreach ($key in $Report.VM.IO.Keys | Sort-Object) {
            "- $key = $($Report.VM.IO[$key].Bytes) bytes ($($Report.VM.IO[$key].Samples) samples)"
        }
        foreach ($node in $Report.Nodes) { "- Node status $($node.Status), current jobs $($node.Jobs) of $($node.Limit)" }
        foreach ($item in ($a.Critical + $a.Warnings)) { "- $item" }
        foreach ($issue in $Report.CollectionErrors) { "- $($issue.Metric) collection: $($issue.Code)" }
        foreach ($note in $a.Cautions) { "- Check: $note" }
        foreach ($item in ($Report.Gaps ?? $a.Missing)) { "- Insufficient data for $item" }
        ''
        '| Metric | Samples | Min | Mean | Max |'
        '|---|---:|---:|---:|---:|'
        foreach ($m in $a.Summary) { "| $($m.Name) | $($m.Samples) | $($m.Min) | $($m.Mean) | $($m.Max) |" }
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
    Assert-SHIRLocalPath $Path
    Set-Content -LiteralPath $Path -Value $body -Encoding utf8 -ErrorAction Stop
}

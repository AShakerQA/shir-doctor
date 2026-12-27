function Test-SHIRHealth {
    <#
    .SYNOPSIS
    Assess a runtime using observations supplied by the caller.
    .EXAMPLE
    Test-SHIRHealth -Metrics $metrics -Nodes $nodes
    #>
    param(
        [array]$Metrics,
        [array]$Nodes,
        [ValidateRange(1, 100)][int]$CPUWarning = 85,
        [ValidateRange(1, 100000)][int]$QueueWarning = 10,
        [ValidateRange(1, [int]::MaxValue)][int]$ExpectedSamples = 1,
        $VM,
        [ValidateRange(1, 100)][int]$VMCPUWarning = 85,
        $WindowStart,
        $WindowEnd
    )
    # Compare the caller's bounds and the minute buckets on the same UTC clock.
    if ($null -ne $WindowStart) { $WindowStart = ConvertTo-SHIRUtcBoundary $WindowStart }
    if ($null -ne $WindowEnd) { $WindowEnd = ConvertTo-SHIRUtcBoundary $WindowEnd }
    $missing = @()
    $warnings = @()
    $critical = @()
    $summary = foreach ($key in 'CpuPercentage', 'AvailableMemory', 'AvailableNodeNumber', 'QueueLength', 'AverageTaskPickupDelay') {
        $blocks = @($Metrics | Where-Object Name -EQ $key)
        $points = @($blocks | ForEach-Object { $_.Points })
        # An assessment can be gated without its enclosing report. Preserve
        # the rejected identity even if another block has sufficient points.
        $identityError = $blocks.ErrorCode -contains 'InvalidMetricIdentity'
        $series = Get-SHIRValidatedSeries $key $points $WindowStart $WindowEnd -Snapshot:(!$WindowEnd -and $points.Count -eq 1)
        $values = @($series.Minutes.Values)
        if ($series.Invalid -or $identityError) { $missing += "$key validity" }
        if ($values.Count -lt $ExpectedSamples) { $missing += $key }
        $stats = $values | Measure-Object -Maximum -Minimum -Average
        if ($key -eq 'AvailableNodeNumber' -and $values.Count) {
            if ($stats.Minimum -eq 0) { $critical += 'No available nodes observed' }
            elseif ($stats.Minimum -lt 1) { $critical += 'Mixed availability observed (minute average below one node)' }
        }
        if ($series.NonPositiveMemory) {
            $warnings += 'Available memory is zero or negative; verify runtime telemetry'
        }
        if ($key -eq 'CpuPercentage' -and $stats.Maximum -ge $CPUWarning) { $warnings += 'CPU threshold reached' }
        if ($key -eq 'QueueLength' -and $stats.Maximum -ge $QueueWarning) { $warnings += 'Queue threshold reached' }
        [pscustomobject]@{
            Name       = $key
            Invalid    = $series.Invalid
            Conflicts  = $series.Conflicts
            Definition = "minute-v1"
            Code       = $(if ($identityError) { 'InvalidMetricIdentity' })
            Verified   = (!$identityError -and !$series.Invalid -and $values.Count -ge $ExpectedSamples)
            Samples    = $values.Count
            Min        = $stats.Minimum
            Mean       = $stats.Average
            Max        = $stats.Maximum
        }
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
    elseif (!(Test-SHIRNodeIdentity $Nodes) -or $Nodes.JobError -contains 'InvalidNodeIdentity') { $missing += 'Node identity' }
    foreach ($node in $Nodes) {
        if ([string]::Equals($node.Status, 'Offline', [StringComparison]::OrdinalIgnoreCase)) { $critical += 'Offline node' }
        elseif ($node.Status -isnot [string] -or !$node.Status.Trim()) { $missing += 'Node status' }
        elseif (!(Test-SHIROnlineStatus $node.Status)) { $warnings += 'Degraded node' }
        if (!(Test-SHIRJobSnapshot $node)) { $missing += 'Job snapshot' }
    }
    if ($VM) {
        $maximum = [long]::MaxValue
        if ($WindowStart -and $WindowEnd) {
            # The collector keeps minute starts in [WindowStart, WindowEnd).
            # A partial first minute is outside that interval.
            $startMinute = Get-SHIRMinute $WindowStart
            $maximum = [math]::Ceiling(($WindowEnd - $startMinute).TotalMinutes)
            if ($WindowStart -gt $startMinute) { $maximum-- }
        }
        foreach ($errorItem in $VM.CollectionErrors) {
            if ($errorItem.Metric -ne 'Available Memory Bytes' -or (Test-SHIREvidenceConflict $errorItem)) {
                $missing += $errorItem.Metric
            }
        }
        foreach ($key in 'Disk Read Bytes', 'Disk Write Bytes', 'Network In Total', 'Network Out Total') {
            # Member access works for both live dictionaries and JSON objects.
            $io = $VM.IO.$key
            if (!(Test-SHIRVMMeasurement $io.Samples $io.Bytes $maximum) -or $io.Samples -lt $ExpectedSamples) { $missing += $key }
        }
        if (!(Test-SHIRVMMemory $VM.AvailableMemory $maximum)) { $missing += 'VM memory validity' }
        $validPeak = (Test-SHIRMeasurement $VM.PeakCPU) -and $VM.PeakCPU -le 100
        if (!$VM.Power -or !$validPeak -or !(Test-SHIRVMCPUProfile $VM)) { $missing += 'VM' }
        if (!(Test-SHIRMeasurement $VM.CPUSamples -Whole) -or $VM.CPUSamples -lt $ExpectedSamples -or
            $VM.CPUSamples -gt $maximum) { $missing += 'VM CPU' }
        if ($validPeak -and $VM.PeakCPU -ge $VMCPUWarning) { $warnings += 'VM CPU threshold reached' }
        if ($VM.Power -and !(Test-SHIRRunningPower $VM.Power)) { $critical += 'VM not running' }
    }
    $state = if ($critical) { 'Critical' } elseif ($warnings) { 'Warning' } elseif ($missing) { 'Unknown' } else { 'Healthy' }
    [pscustomobject]@{
        Health   = $state
        VMConflict = Test-SHIREvidenceConflict $VM.CollectionErrors
        Cautions = $cautions
        Critical = $critical
        Warnings = $warnings
        Missing  = $missing
        Summary  = @($summary)
    }
}

function Invoke-SHIRHealthReport {
    <#
    .SYNOPSIS
    Collect and assess a single SHIR and an optional Azure VM.
    .EXAMPLE
    Invoke-SHIRHealthReport rg-demo adf-demo ir-demo -VMName vm-demo
    #>
    param(
        [Parameter(Mandatory)][string]$ResourceGroupName,
        [Parameter(Mandatory)][string]$DataFactoryName,
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9-]+$')][string]$IntegrationRuntimeName,
        [ValidateRange(1, 168)][int]$LookbackHours = 24,
        [string]$VMName,
        [string]$VMResourceGroup = $ResourceGroupName,
        $Context = (Get-SHIRAzContext),
        [ValidateRange(1, 100)][int]$CPUWarning = 85,
        [ValidateRange(1, 100000)][int]$QueueWarning = 10,
        [ValidateRange(1, 100)][int]$VMCPUWarning = 85,
        [datetime]$EndUtc = [datetime]::UtcNow,
        [switch]$IncludeCapacityAnalysis,
        [hashtable]$MinuteCache
    )
    Assert-SHIRTarget $ResourceGroupName $DataFactoryName $IntegrationRuntimeName
    if ($VMName) {
        Assert-SHIRResourceName VM $VMName
        Assert-SHIRResourceName Group $VMResourceGroup
    }
    $end = Get-SHIRMinute $EndUtc
    $target = @{
        ResourceGroupName      = $ResourceGroupName
        DataFactoryName        = $DataFactoryName
        IntegrationRuntimeName = $IntegrationRuntimeName
        Context                = $Context
    }
    $nodeErrors = @()
    try { $nodes = @(Get-SHIRNode @target) }
    catch {
        $nodes = @()
        # A job read contradicting an empty roster does not make the status read unavailable.
        $source = if ($_.Exception.Data['SHIRJobSnapshot']) { 'Job snapshot' } else { 'Nodes' }
        $nodeErrors += @{Metric = $source; Code = (Get-SHIRFailureCode $_)}
    }
    $metrics = @(Get-SHIRMetric @target -LookbackHours $LookbackHours -End $end)
    $errors = @(foreach ($metric in $metrics) {
            if ($metric.ErrorCode) { [pscustomobject]@{Metric = $metric.Name; Code = $metric.ErrorCode } }
        })
    $errors += $nodeErrors
    foreach ($code in @($nodes.JobError | Where-Object { $_ } | Sort-Object -Unique)) { $errors += @{Metric = "Job snapshot"; Code = $code } }
    $vm = $null
    if ($VMName) {
        try { $vm = Get-SHIRVMHealth $VMResourceGroup $VMName $LookbackHours $Context $end -MinuteCache $MinuteCache }
        catch {
            $vm = [pscustomobject]@{
                Power            = $null
                PeakCPU          = $null
                CollectionErrors = @(@{Metric = "VM"; Code = (Get-SHIRFailureCode $_) })
            }
        }
    }
    if ($vm.CollectionErrors) { $errors += $vm.CollectionErrors }
    $assessmentOptions = @{
        Nodes           = $nodes
        Metrics         = $metrics
        VM              = $vm
        CPUWarning      = $CPUWarning
        VMCPUWarning    = $VMCPUWarning
        QueueWarning    = $QueueWarning
        WindowStart     = $end.AddHours(-$LookbackHours)
        WindowEnd       = $end
        ExpectedSamples = Get-SHIRMinimumSampleCount $LookbackHours
    }
    $result = Test-SHIRHealth @assessmentOptions
    # A rejected roster or a contradictory snapshot against an empty roster
    # leaves no node row on which Test-SHIRHealth could see the identity error.
    if ($nodeErrors.Code -contains 'InvalidNodeIdentity') { $result.Missing += 'Node identity' }
    $report = [pscustomobject]@{
        Schema           = 1
        CollectionErrors = $errors
        Target           = "$($Context.Subscription.Id)/$ResourceGroupName/$DataFactoryName"
        Runtime          = $IntegrationRuntimeName
        EndUtc           = $end
        Hours            = $LookbackHours
        Nodes            = $nodes
        VM               = $vm
        Assessment       = $result
    }
    if ($null -ne $MinuteCache) {
        $queuePoints = @($metrics | Where-Object Name -EQ QueueLength | ForEach-Object { $_.Points })
        $MinuteCache['QueueLength'] = (Get-SHIRValidatedSeries QueueLength $queuePoints $end.AddHours(-$LookbackHours) $end).Minutes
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
    .PARAMETER Format
    Write JSON, Markdown, standalone HTML or a static HTML email body. No mail is sent.
    .PARAMETER PrintStyle
    Choose Plain or Branded when printing the standalone HTML report.
    .PARAMETER View
    Choose Compact or Detailed for standalone HTML. Aggregate exports always use the redacted summary.
    .EXAMPLE
    Export-SHIRReport -Report $report -Path report.md -Format Markdown
    .EXAMPLE
    Export-SHIRReport -Report $report -Path email.html -Format Email
    #>
    param(
        [Parameter(Mandatory)]$Report,
        [Parameter(Mandatory)][string]$Path,
        [ValidateSet('Json', 'Markdown', 'Html', 'Email')]$Format = 'Json',
        [switch]$RedactIdentifiers,
        [ValidateSet('Compact', 'Detailed')][string]$View = 'Compact',
        [ValidateSet('Plain', 'Branded')][string]$PrintStyle = 'Plain'
    )
    $body = if ($RedactIdentifiers) { ConvertTo-SHIRRedactedSummary $Report $Format }
    elseif ($Format -eq 'Json') { $Report | ConvertTo-Json -Depth 16 }
    elseif ($Format -eq 'Email') { ConvertTo-SHIREmail -Report $Report }
    elseif ($Format -eq 'Html') { ConvertTo-SHIRHtml $Report $View $PrintStyle }
    else { ConvertTo-SHIRMarkdown $Report }
    Write-SHIRPrivateFile $Path $body
}

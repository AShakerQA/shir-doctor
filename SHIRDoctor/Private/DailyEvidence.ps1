function Test-SHIROnlineStatus($Status) {
    # Linguistic equality can ignore invisible characters in a provider label.
    return $Status -is [string] -and 'Online'.Equals($Status, [StringComparison]::OrdinalIgnoreCase)
}

function Test-SHIRWorkerVersion($Version) {
    return Test-SHIRAttributionLabel $Version
}

function Get-SHIRVersionSummary($Nodes) {
    # Read each version as a scalar before any PowerShell member enumeration.
    $observed = @(foreach ($node in $Nodes) {
        if (Test-SHIRWorkerVersion $node.Version) { $node.Version }
    })
    $versions = @($observed | Sort-Object -Unique)
    $known = $Nodes -and $observed.Count -eq $Nodes.Count
    # Two different readings prove drift even if another worker lacks a version.
    @{Versions = $versions; Consistent = $(if ($versions.Count -gt 1) { $false } elseif ($known) { $true })}
}

function Get-SHIRNodeIdentityError([switch]$JobSnapshot) {
    # An unreadable source may be allowed in partial mode. Incompatible identities never are.
    $failure = [InvalidOperationException]::new('Expected valid, distinct node identities for the requested runtime.')
    $failure.Data['SHIRCode'] = 'InvalidNodeIdentity'
    $failure.Data['SHIRJobSnapshot'] = $JobSnapshot.IsPresent
    return $failure
}

function Assert-SHIRNodeResponse($Response, $Scope) {
    if ($Response -is [array]) { throw (Get-SHIRNodeIdentityError) }
    foreach ($field in 'ResourceGroupName','DataFactoryName','Name','IntegrationRuntimeName') {
        $name = $Response.$field
        $expected = if ($field -eq 'IntegrationRuntimeName') { $Scope.Name } else { $Scope.$field }
        if ($null -ne $name -and ($name -isnot [string] -or
            !$expected.Equals($name, [StringComparison]::OrdinalIgnoreCase))) { throw (Get-SHIRNodeIdentityError) }
    }
}

function Get-SHIRNodeIndex($Nodes, $Field = 'Name') {
    # Fail before emitting any rows. Node names are case-insensitive throughout the report.
    $index = @{}
    try {
        foreach ($node in $Nodes) {
            $name = $node.$Field
            Assert-SHIRResourceName Node $name
            if ($index.ContainsKey($name)) { throw 'Ambiguous node identity.' }
            $index[$name] = $node
        }
    }
    catch { throw (Get-SHIRNodeIdentityError) }
    return $index
}

function Test-SHIRNodeIdentity($Nodes, [switch]$RequireNames) {
    # Standalone callers can supply anonymous rows. Once named, every worker must be distinct.
    if (!$RequireNames -and !($Nodes | Where-Object { $null -ne $_.Name })) { return $true }
    try { $null = Get-SHIRNodeIndex $Nodes }
    catch { return $false }
    return $true
}

function Get-SHIRNodeInventory($Report, [switch]$RequireNames) {
    # A successful empty read establishes zero. A missing or ambiguous inventory
    # cannot establish even an upper bound on the number of online workers.
    if ($null -eq $Report.Nodes -or $Report.CollectionErrors.Metric -contains 'Nodes') { return }
    # A legacy summary may declare an inventory gap without recording read errors.
    if (!$Report.Nodes -and $null -eq $Report.CollectionErrors -and $Report.Assessment.Missing -contains 'Nodes') { return }
    if (!(Test-SHIRNodeIdentity $Report.Nodes -RequireNames:($RequireNames -or $Report.Schema))) { return }
    $unknown = 0
    $online = @(foreach ($node in $Report.Nodes) {
        if (Test-SHIROnlineStatus $node.Status) { $node }
        elseif ($node.Status -isnot [string] -or !$node.Status.Trim()) { $unknown++ }
    })
    @{
        Minimum = $online.Count
        Maximum = $online.Count + $unknown
        Exact   = $(if (!$unknown) { $online.Count })
        Online  = $online
    }
}

function Test-SHIRJobSnapshot($Node) {
    (Test-SHIRMeasurement $Node.Jobs -Whole) -and (Test-SHIRMeasurement $Node.Limit -Whole) -and $Node.Limit -gt 0
}

function Get-SHIRSlotSummary($Report) {
    $inventory = Get-SHIRNodeInventory $Report
    $available = $remaining = $null
    # Headroom only uses online workers. Failover must also absorb work
    # assigned to unavailable workers, so it needs every job count.
    if ($inventory.Exact -gt 0) {
        $valid = $true
        foreach ($node in $inventory.Online) {
            if (!(Test-SHIRJobSnapshot $node) -or $node.Jobs -gt $node.Limit) { $valid = $false; break }
        }
        if ($valid) {
            $limits = $inventory.Online | Measure-Object Limit -Sum -Maximum
            $available = $limits.Sum - ($inventory.Online | Measure-Object Jobs -Sum).Sum
            if ($inventory.Exact -eq $Report.Nodes.Count -or
                !@($Report.Nodes | Where-Object { !(Test-SHIRJobSnapshot $_) -or $_.Jobs -gt $_.Limit }).Count) {
                $remaining = $limits.Sum - $limits.Maximum - ($Report.Nodes | Measure-Object Jobs -Sum).Sum
            }
        }
    }
    $resilience = if ($null -eq $inventory.Exact) { 'Unknown' } elseif (!$inventory.Exact) { 'NoOnlineNodes' }
    elseif ($inventory.Exact -eq 1) { 'SingleNode' } elseif ($null -eq $remaining) { 'Unknown' }
    elseif ($remaining -lt 0) { 'SlotDeficit' } else { 'SlotsCoverCurrentJobs' }
    @{
        OnlineNodes = $inventory.Exact
        AvailableSlots = $available
        SlotsAfterLargestLoss = $remaining
        Resilience = $resilience
    }
}

function Get-SHIRCapacityRecommendation($Report, $Slots, $Verified) {
    foreach ($tip in $Report.Capacity.Recommendations) {
        if ($tip -like 'Review single-node*' -and ($Slots.OnlineNodes -ne 1 -or $Report.Findings.RuleId -contains 'SHIR004')) { continue }
        if ($tip -like 'All online job slots*' -and $Slots.AvailableSlots -ne 0) { continue }
        if ($tip -like 'Review overlapping*' -and (!$Verified -or $Report.Capacity.State -ne 'SustainedPressure' -or
            $Report.Findings.RuleId -contains 'SHIR005')) { continue }
        $tip
    }
}

function Test-SHIRSlotEvidence($Report) {
    if ($null -eq $Report.Capacity -and $null -eq $Report.Plan) { return $true }
    $slots = Get-SHIRSlotSummary $Report
    foreach ($field in 'OnlineNodes','AvailableSlots','SlotsAfterLargestLoss') {
        $source = if ($field -eq 'SlotsAfterLargestLoss') { $Report.Plan } else { $Report.Capacity }
        if ($null -eq $source) { continue }
        $value = $source.$field
        if ($null -ne $value -and ![SHIRMeasurement]::IsNumeric($value)) { return $false }
        if ($value -ne $slots.$field) { return $false }
    }
    return $null -eq $Report.Plan -or $slots.Resilience.Equals($Report.Plan.Resilience)
}

function Get-SHIRJobTotal($Nodes) {
    if ($Nodes -and !@($Nodes | Where-Object { !(Test-SHIRMeasurement $_.Jobs -Whole) }).Count) {
        ($Nodes | Measure-Object Jobs -Sum).Sum
    }
}

function Get-SHIRWorkloadSummary($Metrics, $Jobs, $Total) {
    $summary = @{
        JobSharePercent = $(if ($Total -gt 0 -and (Test-SHIRMeasurement $Jobs -Whole)) { [math]::Round(100.0 * $Jobs / $Total, 2) })
        PeakCPU = $null
        MinAvailableBytes = $null
    }
    foreach ($metric in $Metrics) {
        if ('CpuPercentage'.Equals($metric.Name)) { $summary.PeakCPU = $metric.Max }
        if ('AvailableMemory'.Equals($metric.Name)) { $summary.MinAvailableBytes = $metric.Min }
    }
    return $summary
}

function Resolve-SHIRNodeMapping($Nodes, $NodeVMMap) {
    $registered = Get-SHIRNodeIndex $Nodes
    $mapping = @{}
    foreach ($key in $NodeVMMap.psbase.Keys) {
        if ($mapping.ContainsKey($key)) { throw 'Ambiguous node mapping.' }
        Assert-SHIRResourceName VM $NodeVMMap[$key]
        if (!$registered.ContainsKey($key)) { throw 'Invalid node or mapped VM.' }
        $mapping[$key] = $NodeVMMap[$key]
    }
    return $mapping
}

function Copy-SHIRVMSnapshot($VM) {
    if ($null -eq $VM) { return }
    # Keep the returned node and primary observations independently editable.
    $copy = $VM.PSObject.Copy()
    if ($VM.IO) {
        $copy.IO = @{}
        foreach ($name in $VM.IO.Keys) { $copy.IO[$name] = $VM.IO[$name].PSObject.Copy() }
    }
    if ($VM.AvailableMemory) { $copy.AvailableMemory = $VM.AvailableMemory.PSObject.Copy() }
    if ($null -ne $VM.CollectionErrors) {
        $copy.CollectionErrors = @(foreach ($issue in $VM.CollectionErrors) { $issue.Clone() })
    }
    return $copy
}

function Test-SHIRMappedVM {
    param($VM, $Minimum, $Maximum, [switch]$AllowIncomplete)
    # Declared gaps permit sparse reads. They cannot explain impossible counts or missing values for observed samples.
    if ($null -eq $VM -or $VM -is [array] -or (Test-SHIREvidenceConflict $VM.CollectionErrors)) { return $false }
    if (!(Test-SHIRVMMemory $VM.AvailableMemory $Maximum) -or !(Test-SHIRVMCPUProfile $VM)) { return $false }
    if ($null -ne $VM.Power -and !(Test-SHIRRunningPower $VM.Power)) { return $false }
    if (!$AllowIncomplete -and (!$VM.Power -or $VM.CPUSamples -lt $Minimum -or
            @($VM.CollectionErrors | Where-Object { $_.Metric -ne 'Available Memory Bytes' }).Count)) { return $false }
    if ($AllowIncomplete -and $VM.CollectionErrors.Metric -contains 'VM' -and $null -eq $VM.CPUSamples) {
        return $null -eq $VM.PeakCPU -and $null -eq $VM.IO -and $null -eq $VM.Power
    }
    if (!(Test-SHIRVMMeasurement $VM.CPUSamples $VM.PeakCPU $Maximum) -or $VM.PeakCPU -gt 100) { return $false }
    foreach ($counter in 'Disk Read Bytes', 'Disk Write Bytes', 'Network In Total', 'Network Out Total') {
        $io = $VM.IO.$counter
        if (!(Test-SHIRVMMeasurement $io.Samples $io.Bytes $Maximum) -or (!$AllowIncomplete -and $io.Samples -lt $Minimum)) { return $false }
    }
    return $true
}

function Add-SHIRNodeEvidence {
    param($Report, $Target, $NodeVMMap, $VMResourceGroup)

    # A failed inventory read does not establish that a configured map is invalid.
    if ($Report.CollectionErrors.Metric -contains 'Nodes') {
        $Report.Requested.NodeWorkload = $true
        $Report | Add-Member -NotePropertyName NodeWorkload -NotePropertyValue @()
        $Report.Gaps += 'Node workload'
        return
    }

    # This daily request already supplies one context, VM group and time window.
    # Reuse only its primary snapshot, including failures. Do not cache across reports.
    $primary = @{}
    $remaining = Resolve-SHIRNodeMapping $Report.Nodes $NodeVMMap
    foreach ($name in @($remaining.psbase.Keys)) {
        if ($remaining[$name] -eq $Report.VMName) {
            $primary[$name] = $remaining[$name]
            $remaining.Remove($name)
        }
    }
    $workloads = @(Get-SHIRNodeWorkload @target -Nodes $Report.Nodes -End $Report.EndUtc -NodeVMMap $remaining -VMResourceGroup $VMResourceGroup)
    $Report.Requested.NodeWorkload = $true
    $Report | Add-Member -NotePropertyName NodeWorkload -NotePropertyValue $workloads
    if (!$workloads -or $workloads.Verified -contains $false) { $Report.Gaps += 'Node workload' }
    $minimum = Get-SHIRMinimumSampleCount $Report.Hours
    foreach ($row in $workloads) {
        if ($primary.ContainsKey($row.Node)) {
            $row.VMName = $primary[$row.Node]
            $row.VM = Copy-SHIRVMSnapshot $Report.VM
        }
        if ($row.VMName -and !(Test-SHIRMappedVM $row.VM $minimum ($Report.Hours * 60))) {
            $Report.Gaps += 'Mapped node VM'
        }
    }
}

function Add-SHIRHistoryEvidence {
    param($Report, $History, $BaselineDays, $VMCPUWarning, $QueueWarning)

    # Topology drift needs yesterday even if its worker profile changed.
    $previous = @($History | Where-Object { (Get-SHIRHistoryAge $_ $Report) -eq 1 })
    if ($previous.Count -ne 1) { $previous = $null } else { $previous = $previous[0] }
    $History = @((Get-SHIRComparisonIndex $Report $History $BaselineDays).Values)
    $trend = @(Get-SHIRTrend $Report $History -Days $BaselineDays)
    $Report | Add-Member -NotePropertyName Trends -NotePropertyValue $trend
    $Report | Add-Member -NotePropertyName Drift -NotePropertyValue ([pscustomobject]@{
            HasPrevious = [bool]$previous
            Changes     = @(Get-SHIRDrift $Report $previous)
        })
    if ($Report.Requested.Pipeline) {
        $Report | Add-Member -NotePropertyName TransferAnomalies -NotePropertyValue @(Get-SHIRTransferAnomaly $Report $History)
    }
    if ($Report.Requested.Capacity) {
        $outlook = @(Get-SHIROutlook $Report $History $VMCPUWarning $QueueWarning)
        $Report | Add-Member -NotePropertyName Outlook -NotePropertyValue $outlook
    }
    $History
}

function Test-SHIRProfileRoster($Report, $Settings) {
    if ($Settings.Count -ne 9 -or $Settings[8] -isnot [array]) { return $false }
    # A standalone transfer summary may contain the thresholds without a roster.
    if ($null -eq $Report.Nodes) { return $true }
    if ($Report.Schema -eq 2) {
        if ($Report.Requested.VM -isnot [bool]) { return $false }
        # A missing mapping is itself part of the profile. Older snapshots
        # may omit the unused VM fields or represent them as empty strings.
        if (!$Report.Requested.VM) {
            if ($null -ne $Report.VM) { return $false }
            foreach ($name in $Report.VMName, $Settings[6]) {
                if ($null -ne $name -and ($name -isnot [string] -or $name.Length)) { return $false }
            }
            if ($null -ne $Report.VMResourceGroup -and ($Report.VMResourceGroup -isnot [string] -or
                $Settings[5] -isnot [string] -or !$Report.VMResourceGroup.Equals($Settings[5], [StringComparison]::OrdinalIgnoreCase))) { return $false }
        }
    }
    if ($Report.Nodes -isnot [array] -or $Report.Nodes.Count -ne $Settings[8].Count -or
        !(Test-SHIRNodeIdentity $Report.Nodes -RequireNames)) { return $false }
    $expected = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($node in $Report.Nodes) {
        if ($null -ne $node.Limit -and !(Test-SHIRMeasurement $node.Limit -Whole)) { return $false }
        $null = $expected.Add("$($node.Name):$($node.Limit)")
    }
    foreach ($key in $Settings[8]) {
        if ($key -isnot [string] -or !$expected.Remove($key)) { return $false }
    }
    return !$expected.Count
}

function Test-SHIRReportSchema($Report) {
    # Legacy standalone summaries can omit a schema. An explicit version
    # must be supported, even for direct callers bypassing history import.
    $fields = @(Get-SHIRFieldName $Report)
    if ($fields -notcontains 'Schema') { return !($fields -contains 'ModuleVersion' -and $fields -contains 'StartUtc') }
    if ($Report.Schema -isnot [int] -and $Report.Schema -isnot [long]) { return $false }
    return $Report.Schema -eq 2 -or ($Report.Schema -eq 1 -and $fields -notcontains 'Requested' -and
        !($fields -contains 'ModuleVersion' -and $fields -contains 'StartUtc'))
}

function Get-SHIRHistoryAge($Day, $Report) {
    if (!$Day -or !(Test-SHIRReportSchema $Day) -or ($Day.Schema -eq 2 -and $Day.Nodes -isnot [array])) { return }
    foreach ($key in 'Target', 'Runtime') {
        if ($null -eq $Day.$key -and $null -eq $Report.$key -and $Day.Schema -ne 2) { continue }
        if ($Day.$key -isnot [string] -or $Report.$key -isnot [string] -or [string]::IsNullOrWhiteSpace($Day.$key) -or
            !$Day.$key.Equals($Report.$key, [StringComparison]::OrdinalIgnoreCase)) { return }
    }
    if ($Day.Schema -eq 2 -or $null -ne $Day.Hours -or $null -ne $Report.Hours) {
        if (!(Test-SHIRMeasurement $Day.Hours -Whole) -or $Day.Hours -ne 24) { return }
    }
    $end = ConvertTo-SHIRUtcDate $Report.EndUtc
    $cutoff = ConvertTo-SHIRUtcDate $Day.EndUtc
    if (!$end -or !$cutoff -or $end.TimeOfDay -ne $cutoff.TimeOfDay) { return }
    if ($Day.Schema -eq 2 -or $null -ne $Day.StartUtc) {
        $start = ConvertTo-SHIRUtcDate $Day.StartUtc
        if (!$start -or ($cutoff - $start).Ticks -ne [timespan]::TicksPerDay) { return }
    }
    ($end - $cutoff).Days
}

function Get-SHIRComparisonIndex($Report, $History, $Days, [switch]$IncludeToday) {
    # Match a window only after checking its own identity. Never discard an
    # independent valid signal merely because another signal was unavailable.
    $index = @{}
    if ((Get-SHIRHistoryAge $Report $Report) -ne 0) { return $index }
    $comparisonKey = $Report.ComparisonProfile
    if ($null -ne $comparisonKey) {
        try { $null = Get-SHIRGateLimit $Report } catch { return $index }
    }
    if ($IncludeToday) { $index[0] = $Report }
    foreach ($old in $History) {
        $age = Get-SHIRHistoryAge $old $Report
        if ($null -eq $age -or $age -lt 0 -or $age -gt $Days -or (!$age -and !$IncludeToday)) { continue }
        # Older unprofiled windows remain comparable with each other.
        if ($null -eq $comparisonKey) {
            if ($null -ne $old.ComparisonProfile) { continue }
        }
        else {
            if ($old.ComparisonProfile -isnot [string] -or
                !$comparisonKey.Equals($old.ComparisonProfile, [StringComparison]::OrdinalIgnoreCase)) { continue }
            try { $null = Get-SHIRGateLimit $old } catch { continue }
        }
        if ($index.ContainsKey($age)) { throw 'Duplicate daily report.' }
        $index[$age] = $old
    }
    $index
}

function Get-SHIRHistoryPipeline($Day) {
    # Older snapshots can count the same run twice yet still claim complete
    # inspection. Exclude their pipeline figures without losing independent signals.
    $p = $Day.Pipeline
    if (!$p -or !(Test-SHIRPipelineWindow $Day)) { return }
    if (!$p.Incomplete -and $Day.Gaps -notcontains 'Pipeline detail incomplete' -and
        (Test-SHIRFactoryEvidence $p -CheckCopies -ReportEnd $Day.EndUtc)) { return $p }
    # A missing inspection invalidates transfer comparisons, but the factory
    # outcomes can still be independently reconciled. Never edit a saved day.
    if (Test-SHIRFactoryEvidence $p -ReportEnd $Day.EndUtc) {
        @{
            Incomplete = $true
            FactorySucceeded = $p.FactorySucceeded
            FactoryFailures = $p.FactoryFailures
            SuccessPercent = $p.SuccessPercent
        }
    }
}

function Test-SHIRVerifiedMinute($Day, $Row, $Hours = 24, [switch]$CheckPressure) {
    # Check each signal separately. An unusable queue peak need not discard CPU history.
    if (!(Test-SHIRSignalIdentity $Day $Row.Name) -or $Row.Verified -isnot [bool] -or !$Row.Verified -or $Row.Invalid -or
        !(Test-SHIRMeasurement $Row.Samples -Whole) -or $Row.Samples -lt (Get-SHIRMinimumSampleCount $Hours) -or
        $Row.Samples -gt ($Hours * 60) -or $Day.Assessment.Missing -contains $Row.Name -or
        $Day.Assessment.Missing -contains "$($Row.Name) validity") { return $false }
    # Standalone callers may supply only the statistic they need. Daily snapshots
    # carry the whole range, including a count of rejected observations.
    if ($Day.Schema -eq 2 -and ($Row.Definition -cne 'minute-v1' -or !(Test-SHIRMeasurement $Row.Invalid -Whole))) { return $false }
    if ($Day.Schema -eq 2 -or ($null -ne $Row.Min -and $null -ne $Row.Mean -and $null -ne $Row.Max)) {
        if (!(Test-SHIRMetricRange $Row ($Hours * 60))) { return $false }
        if ($Row.Name -eq 'CpuPercentage' -and $Row.Samples -ge 60 -and $Row.Min -eq $Row.Max) { return $false }
        # Pressure evaluation resolves the same hourly series while bounding the run.
        if (!$CheckPressure -and $Day.Hourly -and $Row.Name -in 'CpuPercentage','AvailableMemory','QueueLength') {
            $hourly = Resolve-SHIRHourlySeries $Day $Row.Name
            if ($hourly -and !$hourly.Consistent) { return $false }
        }
    }
    return $true
}

function Compare-SHIRDayIndex($Report, $DaysByDate, $Days, $ChangePercent) {
    function Test-Summary($row, $day) {
        if (!(Test-SHIRMeasurement $row.Mean)) { return $false }
        if ($row.Name -in 'VMMeanCPU', 'P95CopySeconds', 'FactoryFailures', 'WeightedBytesPerSecond') {
            return $row.Definition -eq 'daily-v1' -and $row.Verified -is [bool] -and $row.Verified -and
                $day.Assessment.Missing -notcontains "$($row.Name) validity"
        }
        $row.Definition -eq 'minute-v1' -and (Test-SHIRVerifiedMinute $day $row) -and
        ($row.Name -ne 'AvailableMemory' -or ($row.Min -gt 0 -and $row.Mean -gt 0))
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($metric in $Report.Assessment.Summary) {
        if (!$seen.Add($metric.Name)) { continue }
        $unique = @($Report.Assessment.Summary | Where-Object Name -EQ $metric.Name).Count -eq 1
        $means = @(foreach ($old in $DaysByDate.Values) {
                $rows = @($old.Assessment.Summary | Where-Object Name -EQ $metric.Name)
                if ($rows.Count -eq 1 -and (Test-Summary $rows[0] $old)) { $rows[0].Mean }
            })
        $baseline = $null
        $change = $null
        $median = $mad = $outlier = $null
        $state = 'Unknown'
        if ($unique -and $means.Count -eq $Days -and (Test-Summary $metric $Report)) {
            $median = Get-SHIRMedian $means
            $mad = Get-SHIRMedian @($means | ForEach-Object { [math]::Abs($_ - $median) })
            $delta = [math]::Abs($metric.Mean - $median)
            # Allow only floating-point noise from up to 30 summed daily measurements.
            $outlier = ($delta -gt 3 * 1.4826 * $mad -and $delta -ge $median * ($ChangePercent / 100.0 - 1e-14))
            $baseline = ($means | Measure-Object -Average).Average
            if ($baseline -gt 0) {
                # Compare the original measurement with the threshold. Round only the displayed change.
                $difference = ([double]$metric.Mean - $baseline) / $baseline
                $direction = if ($metric.Name -in 'AvailableMemory', 'AvailableNodeNumber', 'WeightedBytesPerSecond') { -1.0 } else { 1.0 }
                $state = if ($direction * $difference -ge $ChangePercent / 100.0 - 1e-14) { 'Regression' } else { 'Stable' }
                $change = [math]::Round(100.0 * $difference, 2)
            }
            else { $state = 'ZeroBaseline' }
        }
        [pscustomobject]@{
            Median        = $median
            MAD           = $mad
            Outlier       = $outlier
            Name          = $metric.Name
            Current       = $metric.Mean
            Days          = $means.Count
            Baseline      = $baseline
            ChangePercent = $change
            State         = $state
        }
    }
}

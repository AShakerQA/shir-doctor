function Format-SHIRHostSection($Report, $Detailed) {
    $vm = $Report.VM
    $status = $Report.Components
    $showGuest = $status.Guest -and $status.Guest -ne 'Skipped'
    if ($vm -or $status.Nodes -or $status.Telemetry -or $status.VM -eq 'Unknown' -or $showGuest) {
        '<dl class="facts">'
        if ($status.Nodes) { "<div><dt>Nodes now</dt><dd>$(Format-SHIRCell $status.Nodes)</dd></div>" }
        if ($status.Telemetry) { "<div><dt>Runtime telemetry</dt><dd>$(Format-SHIRCell $status.Telemetry)</dd></div>" }
        if ($showGuest) {
            "<div><dt>Guest</dt><dd>$(Format-SHIRCell $status.Guest)</dd></div>"
        }
        if ($vm -or $status.VM -eq 'Unknown') {
            $power = if ($vm.Power) { $vm.Power -replace '^PowerState/', '' } else { 'Unknown' }
            "<div><dt>VM now</dt><dd>$(Format-SHIRCell $power)</dd></div>"
        }
        if ($vm) {
            "<div><dt>VM CPU avg / P95 (%)</dt><dd>$(Format-SHIRCell $vm.AverageCPU) / $(Format-SHIRCell $vm.P95CPU)</dd></div>"
            $memory = if ($Report.Schema -ne 2 -or (Test-SHIRVMMemory $vm.AvailableMemory ($Report.Hours * 60))) { $vm.AvailableMemory }
            "<div><dt>Min available VM memory</dt><dd>$(Format-SHIRMemory $memory.MinBytes)</dd>"
            if ($null -ne $memory.Samples) {
                "<dd class='note'>$(Format-SHIRCell $memory.Samples) min sampled$(Format-SHIRSignalNote $Report VMMemory)</dd>"
            }
            '</div>'
        }
        '</dl>'
    }
    $hourly = [Collections.Generic.List[object]]::new()
    if ($Report.Hourly) {
        '<div class="charts">'
        $labels = [ordered]@{
            CpuPercentage   = 'Runtime CPU (%)'
            AvailableMemory = 'Runtime memory (GiB)'
            QueueLength     = 'Queue (tasks)'
        }
        foreach ($signal in $labels.Keys) {
            $rows = (Resolve-SHIRHourlySeries $Report $signal).Rows
            if (!$rows) { continue }
            $hourly.AddRange($rows)
            $scale = if ($signal -eq 'AvailableMemory') { 1GB } else { 1 }
            $quality = ($Report.Coverage | Where-Object Signal -EQ $signal).State
            ConvertTo-SHIRChart $rows $labels[$signal] $scale $quality
        }
        '</div><p class="note">Hourly means, scaled separately. Amber dashes mark missing hours.</p>'
    }
    if ($Report.Nodes -or $Report.NodeWorkload -or $Report.Availability -or $Report.Reliability) {
        Format-SHIRDisclosure 'Nodes and reliability' $Detailed
        if ($Report.Nodes) {
            Format-SHIRTable 'Current nodes' $Report.Nodes ([ordered]@{
                    Name    = 'Node'
                    Status  = 'Status'
                    Version = 'Version'
                    Jobs    = 'Jobs'
                    Limit   = 'Limit'
                })
        }
        if ($Report.NodeWorkload) {
            $total = Get-SHIRJobTotal $Report.Nodes
            try { $registered = Get-SHIRNodeIndex $Report.Nodes }
            catch { $registered = @{} }
            $workloads = foreach ($row in $Report.NodeWorkload) {
                if (!$row.Metrics) { $row; continue }
                $node = if ($row.Node -is [string]) { $registered[$row.Node] }
                $summary = Get-SHIRWorkloadSummary $row.Metrics $node.Jobs $total
                $summary.Node = $row.Node
                $summary.VMName = $row.VMName
                $summary.Verified = $row.Verified -and $node -and [object]::Equals($row.Jobs, $node.Jobs) -and
                    $row.Metrics.Verified -notcontains $false
                $summary
            }
            Format-SHIRTable 'Node workload' $workloads ([ordered]@{
                    Node              = 'Node'
                    VMName            = 'Mapped VM'
                    JobSharePercent   = 'Job share now (%)'
                    PeakCPU           = 'Peak CPU (%)'
                    MinAvailableBytes = 'Min memory'
                    Verified          = 'Verified'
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
        '</details>'
    }
    if ($Report.Assessment.Summary -or $Report.Hourly) {
        Format-SHIRDisclosure 'Runtime observations and hourly coverage' $Detailed
        Format-SHIRTable 'Runtime observations' $Report.Assessment.Summary ([ordered]@{
                Name    = 'Metric'
                Samples = 'Minutes'
                Invalid = 'Rejected'
                Min     = 'Min'
                Mean    = 'Mean'
                Max     = 'Max'
            })
        if ($hourly.Count) {
            Format-SHIRTable 'Hourly samples' $hourly ([ordered]@{
                    Name     = 'Metric'
                    StartUtc = 'Start UTC'
                    Samples  = 'Minutes / 60'
                    Mean     = 'Mean (memory in GiB)'
                })
        }
        '</details>'
    }
    $counters = @(Get-SHIRFieldName $vm.IO | Sort-Object)
    if ($counters.Count) {
        Format-SHIRDisclosure 'VM disk and network totals' $Detailed
        $io = foreach ($key in $counters) {
            [pscustomobject]@{
                Metric  = $key
                Bytes   = $vm.IO.$key.Bytes
                Samples = $vm.IO.$key.Samples
            }
        }
        Format-SHIRTable 'VM I/O' $io ([ordered]@{
                Metric  = 'Metric'
                Bytes   = 'Observed'
                Samples = 'Minutes'
            })
        '</details>'
    }
    if ($Report.Guest) {
        $guest = $Report.Guest
        Format-SHIRDisclosure 'Guest counters' $Detailed
        "<p>Agent: $(Format-SHIRCell $guest.Agent) / Perf: $(Format-SHIRCell $guest.Sources.Perf) / InsightsMetrics: $(Format-SHIRCell $guest.Sources.InsightsMetrics)</p>"
        foreach ($source in Get-SHIRFieldName $guest.QueryErrors) { "<p>$(Format-SHIRCell $source): $(Format-SHIRCell $guest.QueryErrors.$source)</p>" }
        Format-SHIRTable 'Observed counters' $Report.Guest.Counters ([ordered]@{
                Signal    = 'Signal'
                Source    = 'Source'
                Volume    = 'Volume'
                MinimumMB = 'Minimum MB'
                Samples   = 'Minutes'
            })
        '</details>'
    }
}

function Format-SHIRPlanningSection($Report, $Detailed) {
    $capacity = $Report.Capacity
    $plan = $Report.Plan
    if (!$capacity -and !$plan) { return }
    $slots = Get-SHIRSlotSummary $Report
    $verified = !$capacity -or (Test-SHIRPressureEvidence $Report)
    '<dl class="facts">'
    if ($capacity) {
        $state = if ($verified) { $capacity.State -creplace '([a-z])([A-Z])', '$1 $2' } else { 'Unknown' }
        "<div><dt>Queued pressure</dt><dd>$(Format-SHIRCell $state)</dd></div>"
        "<div><dt>Online nodes</dt><dd>$(Format-SHIRCell $slots.OnlineNodes)</dd></div>"
        "<div><dt>Free slots now</dt><dd>$(Format-SHIRCell $slots.AvailableSlots)</dd></div>"
    }
    if ($plan) {
        $resilience = $slots.Resilience -creplace '([a-z])([A-Z])', '$1 $2'
        "<div><dt>Resilience</dt><dd>$(Format-SHIRCell $resilience)</dd></div>"
        "<div><dt>Slots after largest loss</dt><dd>$(Format-SHIRCell $slots.SlotsAfterLargestLoss)</dd></div>"
    }
    '</dl>'
    if ($capacity.Pressure -or $plan -or $capacity.Recommendations) {
        Format-SHIRDisclosure 'Sizing evidence' $Detailed
        if ($verified) {
            Format-SHIRTable 'Queued pressure' $capacity.Pressure ([ordered]@{
                    Metric                       = 'Signal'
                    MatchedMinutes               = 'Matched minutes'
                    LongestQueuedPressureMinutes = 'Longest streak (minutes)'
                })
        }
        foreach ($tip in $capacity.Recommendations) {
            if ($tip -like 'Review single-node*' -and ($slots.OnlineNodes -ne 1 -or $Report.Findings.RuleId -contains 'SHIR004')) { continue }
            if ($tip -like 'All online job slots*' -and $slots.AvailableSlots -ne 0) { continue }
            if ($tip -like 'Review overlapping*' -and (!$verified -or $Report.Findings.RuleId -contains 'SHIR005')) { continue }
            "<p>$(Format-SHIRCell $tip)</p>"
        }
        if ($plan -and $verified) {
            $pressure = $plan.State -creplace '([a-z])([A-Z])', '$1 $2'
            "<p>$(Format-SHIRCell $pressure) &middot; $(Format-SHIRCell $plan.VerifiedWindows) / $(Format-SHIRCell $plan.RequiredWindows) days verified &middot; $(Format-SHIRCell $plan.PressureDays) pressure days</p>"
        }
        if ($Report.Plan.EstimatedMonthlyCost) {
            Format-SHIRTable 'Monthly scenario (supplied rates only)' @($Report.Plan.EstimatedMonthlyCost) ([ordered]@{
                    Currency    = 'Currency'
                    Hours       = 'Hours'
                    Current     = 'Current'
                    Alternative = 'Alternative'
                    Difference  = 'Current minus alternative'
                })
        }
        '</details>'
    }
}

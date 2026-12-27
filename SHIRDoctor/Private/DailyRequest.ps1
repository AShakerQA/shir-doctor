function Assert-SHIRDailyRequest {
    param($Target, $Options, $End)

    if ($Options.FactoryGroupAlertsOnly -and
        (!$Options.IncludeAudit -or $Options.FleetTargets -or [string]::IsNullOrWhiteSpace($Target.ResourceGroupName))) {
        throw 'Factory group alert discovery requires audit and one explicit factory target.'
    }
    if (!$Target.Context.Subscription.Id) { throw 'An Azure subscription context is required.' }
    Assert-SHIRTarget $Target.ResourceGroupName $Target.DataFactoryName $Target.IntegrationRuntimeName
    if ($Options.VMName) { Assert-SHIRResourceName VM $Options.VMName }
    if ($Options.ContainsKey('VMResourceGroup')) { Assert-SHIRResourceName Group $Options.VMResourceGroup }
    foreach ($key in $Options.NodeVMMap.psbase.Keys) {
        Assert-SHIRResourceName Node $key
        Assert-SHIRResourceName VM $Options.NodeVMMap[$key]
    }
    if (($Options.IncludeVM -or $Options.IncludeGuestMetrics) -and !$Options.VMName) {
        throw 'VMName is required for VM collection.'
    }
    if ($Options.IncludeGuestMetrics -and (!$Options.WorkspaceId -or $Options.WorkspaceId -eq [guid]::Empty)) {
        throw 'Supply WorkspaceId for guest metrics.'
    }
    if (($Options.GuestMemoryFloorMB -or $Options.GuestDiskFloorMB) -and !$Options.IncludeGuestMetrics) {
        throw "Thresholds require guest metrics."
    }
    if ($Options.GuestDiskFloorMB) {
        $invalidVolumes = @($Options.GuestVolumes | Where-Object { $_ -cnotmatch '\A[A-Za-z]:\z' })
        if (!$Options.GuestVolumes -or $invalidVolumes.Count) { throw 'Specify Windows drive labels such as C:.' }
    }

    if ($Options.ActivityRoles.psbase.Count -and !$Options.IncludePipeline) {
        throw "Activity roles require pipeline collection"
    }
    if ($Options.ActivityRoles) { Assert-SHIRRoleMap $Options.ActivityRoles }
    if ($null -ne $Options.Policy) { Assert-SHIRPolicy $Options.Policy }
    if ($null -ne $Options.Objectives) { Assert-SHIRObjective $Options.Objectives }
    if ($Options.FleetTargets) {
        $primary = "$($Target.ResourceGroupName)/$($Target.DataFactoryName)/$($Target.IntegrationRuntimeName)"
        Assert-SHIRFleetTarget $Options.FleetTargets $primary
    }
    if ($Options.ContainsKey('History') -and $Target.LookbackHours -ne 24) {
        throw 'Daily history requires 24 hours.'
    }

    $rates = $Options.CostScenario ?? @{}
    foreach ($key in $rates.psbase.Keys) {
        if ($key -notin 'CurrentHourlyRate', 'AlternativeHourlyRate', 'Currency', 'MonthlyHours') { throw 'Unexpected scenario field' }
    }
    if ($Options.CostScenario) { $null = Get-SHIRCost @rates }

    if ($Options.PipelineSchedule) {
        if (!$Options.IncludePipeline -or $Target.LookbackHours -ne 24 -or $End.TimeOfDay.Ticks -or $End -gt [datetime]::UtcNow) {
            throw 'Schedule requires pipeline data for a completed UTC day.'
        }
        Assert-SHIRSchedule $Options.PipelineSchedule
    }
}

function Add-SHIRSourceEvidence {
    param($Report, $Target, $ActivityRoles, $MaxRuns, $WorkspaceId)

    if ($Report.Requested.Pipeline) {
        try {
            $Report.Pipeline = Get-SHIRPipelinePerformance @Target -ActivityRoles $ActivityRoles -MaxRuns $MaxRuns -End $Report.EndUtc
            if ($Report.Pipeline.Incomplete) { $Report.Gaps += 'Pipeline detail incomplete' }
        }
        catch { $Report.Gaps += "Pipeline query failed ($(Get-SHIRFailureCode $_))" }
    }
    if ($Report.Requested.Guest) {
        try {
            $guestParams = @{
                ResourceGroupName = $Report.VMResourceGroup
                VMName            = $Report.VMName
                WorkspaceId       = $WorkspaceId
                LookbackHours     = $Report.Hours
                End               = $Report.EndUtc
                Context           = $Target.Context
            }
            $Report.Guest = Get-SHIRGuestHealth @guestParams
            if ($Report.Guest.QueryErrors.Count) { $Report.Gaps += 'Guest query incomplete' }
            foreach ($signal in 'Disk', 'Memory') {
                $rows = @($Report.Guest.Counters | Where-Object Signal -EQ $signal)
                if (!$rows -or $rows.Sufficient -contains $false) { $Report.Gaps += "Guest $signal" }
            }
        }
        catch { $Report.Gaps += "Guest query failed ($(Get-SHIRFailureCode $_))" }
    }
}

function Add-SHIRDailyCheck {
    param($Report, $Target, $Options, $Cache, $VMCPUWarning, $NodeVMMap)

    if ($Options.PipelineSchedule) {
        $Report | Add-Member -NotePropertyName ServiceLevels -NotePropertyValue @(Get-SHIRServiceLevel $Report.Pipeline $Options.PipelineSchedule)
        if ($Report.ServiceLevels.State -contains 'Unknown') { $Report.Gaps += 'Service levels' }
    }
    if ($Options.IncludeNodeWorkload -or $NodeVMMap.psbase.Count) {
        Add-SHIRNodeEvidence $Report $Target $NodeVMMap $Report.VMResourceGroup
    }
    if ($null -ne $Options.Policy) {
        $checks = @(Test-SHIRPolicy $Report $Options.Policy -GuestVolumes $Options.GuestVolumes)
        $Report | Add-Member -NotePropertyName PolicyResults -NotePropertyValue $checks
        $missingQueue = $Options.Policy.thresholds.ContainsKey('maximumQueueSeconds') -and
            ($Report.Pipeline.Incomplete -or @($Report.Pipeline.Copies | Where-Object { $null -eq $_.QueueSeconds }).Count)
        # A low reading on C: must not hide the missing measurement for D:.
        $missingDisk = $Options.Policy.thresholds.ContainsKey('minimumDiskFreeGB') -and
            !(Get-SHIRGuestPolicyEvidence $Report.Guest.Counters Disk $Options.GuestVolumes).Complete
        if ($missingQueue -or $missingDisk -or $checks.State -contains 'Unknown') { $Report.Gaps += 'Policy evidence' }
    }
    if ($Options.IncludeDependencies) {
        $map = Get-SHIRDependencyMap $Target.ResourceGroupName $Target.DataFactoryName $Target.Context
        $Report | Add-Member -NotePropertyName Dependencies -NotePropertyValue $map
        if ($map.Errors -or $map.Unresolved) { $Report.Gaps += 'Factory references' }
    }
    $timeline = Get-SHIRTimeline $Report $Cache $VMCPUWarning $Target.Context $Options.IncludeActivityLog
    $Report | Add-Member -NotePropertyName Timeline -NotePropertyValue $timeline
    if ($timeline.Errors) { $Report.Gaps += 'Activity log' }
    Add-SHIRComponentHealth $Report $Options.GuestMemoryFloorMB $Options.GuestDiskFloorMB $Options.GuestVolumes
    $Report.Complete = !$Report.Gaps
}

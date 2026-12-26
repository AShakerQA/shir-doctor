function Invoke-SHIRDailyReport {
    <#
    .SYNOPSIS
    Produce a combined report for one runtime and its explicitly mapped VM.
    .EXAMPLE
    Invoke-SHIRDailyReport rg-demo adf-demo ir-demo -VMName vm-demo -IncludePipeline
    #>
    param(
        [Parameter(Mandatory)][string]$ResourceGroupName,
        [Parameter(Mandatory)][string]$DataFactoryName,
        [Parameter(Mandatory)][string]$IntegrationRuntimeName,
        [string]$VMName,
        [string]$VMResourceGroup = $ResourceGroupName,
        [switch]$IncludeVM,
        [switch]$IncludeCapacityAnalysis,
        [switch]$IncludePipeline,
        [switch]$IncludeGuestMetrics,
        [guid]$WorkspaceId,
        [ValidateRange(1, 5000)][int]$MaxRuns = 100,
        [ValidateRange(1, 168)][int]$LookbackHours = 24,
        [datetime]$EndUtc = [datetime]::UtcNow,
        [ValidateRange(1, 100)][int]$CPUWarning = 85,
        [ValidateRange(1, 100)][int]$VMCPUWarning = 85,
        [ValidateRange(1, 100000)][int]$QueueWarning = 10,
        $Context = (Get-AzContext),
        [array]$History,
        [ValidateSet(7, 30)][int]$BaselineDays = 7,
        [ValidateRange(0, 2147483647)][int]$GuestMemoryFloorMB = 0,
        [ValidateRange(0, 2147483647)][int]$GuestDiskFloorMB = 0,
        [string[]]$GuestVolumes,
        [hashtable]$ActivityRoles = @{},
        [switch]$IncludeNodeWorkload,
        [hashtable]$NodeVMMap = @{},
        [hashtable]$CostScenario,
        [array]$PipelineSchedule,
        [switch]$IncludeAudit,
        [hashtable]$Policy,
        [switch]$IncludeActivityLog,
        [switch]$IncludeDependencies,
        [hashtable]$Objectives,
        [array]$FleetTargets,
        [switch]$FactoryGroupAlertsOnly
    )
    if ($FactoryGroupAlertsOnly -and (!$IncludeAudit -or $FleetTargets -or [string]::IsNullOrWhiteSpace($ResourceGroupName))) {
        throw 'Factory group alert discovery requires audit and one explicit factory target.'
    }
    if (!$Context.Subscription.Id) { throw 'An Azure subscription context is required.' }
    if (($IncludeVM -or $IncludeGuestMetrics) -and !$VMName) { throw 'VMName is required for VM collection.' }
    if ($IncludeGuestMetrics -and (!$WorkspaceId -or $WorkspaceId -eq [guid]::Empty)) { throw 'Supply WorkspaceId for guest metrics.' }
    if (($GuestMemoryFloorMB -or $GuestDiskFloorMB) -and !$IncludeGuestMetrics) { throw "Thresholds require guest metrics." }
    if ($GuestDiskFloorMB) {
        $invalidVolumes = @($GuestVolumes | Where-Object { $_ -cnotmatch '\A[A-Za-z]:\z' })
        if (!$GuestVolumes -or $invalidVolumes) { throw 'Specify Windows drive labels such as C:.' }
    }
    if ($ActivityRoles.psbase.Count -and !$IncludePipeline) { throw "Activity roles require pipeline collection" }
    Assert-SHIRRoleMap $ActivityRoles
    if ($null -ne $Policy) { Assert-SHIRPolicy $Policy }
    if ($null -ne $Objectives) { Assert-SHIRObjective $Objectives }
    if ($FleetTargets) { Assert-SHIRFleetTarget $FleetTargets "$ResourceGroupName/$DataFactoryName/$IntegrationRuntimeName" }
    $clock = [diagnostics.stopwatch]::StartNew()
    if ($PSBoundParameters.ContainsKey('History') -and $LookbackHours -ne 24) { throw 'Daily history requires 24 hours.' }

    $options = @{}
    foreach ($key in $CostScenario.psbase.Keys) {
        if ($key -notin 'CurrentHourlyRate', 'AlternativeHourlyRate', 'Currency', 'MonthlyHours') { throw 'Unexpected scenario field' }
        $options[$key] = $CostScenario[$key]
    }
    if ($CostScenario) { $null = Get-SHIRCost @options }
    $end = Get-SHIRMinute $EndUtc
    if ($PipelineSchedule) {
        if (!$IncludePipeline -or $LookbackHours -ne 24 -or $end.TimeOfDay.Ticks -or $end -gt [datetime]::UtcNow) {
            throw 'Schedule requires pipeline data for a completed UTC day.'
        }
        Assert-SHIRSchedule $PipelineSchedule
    }

    $target = @{
        ResourceGroupName = $ResourceGroupName
        DataFactoryName = $DataFactoryName
        IntegrationRuntimeName = $IntegrationRuntimeName
        LookbackHours = $LookbackHours
        Context = $Context
    }
    $cache = @{}
    $healthOptions = @{
        MinuteCache = $cache
        IncludeCapacityAnalysis = $IncludeCapacityAnalysis
        EndUtc = $end
        VMName = $VMName
        VMResourceGroup = $VMResourceGroup
        CPUWarning = $CPUWarning
        VMCPUWarning = $VMCPUWarning
        QueueWarning = $QueueWarning
    }
    $report = Invoke-SHIRHealthReport @target @healthOptions

    $pipeline = $null
    $guest = $null
    $gaps = @($report.Assessment.Missing)
    if ($IncludePipeline) {
        try {
            $pipeline = Get-SHIRPipelinePerformance @target -ActivityRoles $ActivityRoles -MaxRuns $MaxRuns -End $end
            if ($pipeline.Incomplete) { $gaps += 'Pipeline detail incomplete' }
        }
        catch { $gaps += "Pipeline query failed ($(Get-SHIRFailureCode $_))" }
    }
    if ($IncludeGuestMetrics) {
        try {
            $guest = Get-SHIRGuestHealth $VMResourceGroup $VMName -WorkspaceId $WorkspaceId -LookbackHours $LookbackHours -End $end -Context $Context
            if ($guest.QueryErrors.Count) { $gaps += 'Guest query incomplete' }
            foreach ($signal in 'Disk', 'Memory') {
                $rows = @($guest.Counters | Where-Object Signal -EQ $signal)
                if (!$rows -or $rows.Sufficient -contains $false) { $gaps += "Guest $signal" }
            }
        }
        catch { $gaps += "Guest query failed ($(Get-SHIRFailureCode $_))" }
    }

    $report | Add-Member -NotePropertyName Schema -NotePropertyValue 2 -Force
    $report | Add-Member -NotePropertyMembers @{
        ModuleVersion   = $ExecutionContext.SessionState.Module.Version.ToString()
        StartUtc        = $end.AddHours(-$LookbackHours)
        VMName          = $VMName
        VMResourceGroup = $VMResourceGroup
        Pipeline        = $pipeline
        Guest           = $guest
        Gaps            = $gaps
        Complete        = (!$gaps)
        Requested       = @{
            Capacity = [bool]$IncludeCapacityAnalysis
            History  = $PSBoundParameters.ContainsKey("History")
            VM       = [bool]$VMName
            Pipeline = [bool]$IncludePipeline
            Guest    = [bool]$IncludeGuestMetrics
        }
    }

    if ($PipelineSchedule) {
        $report | Add-Member -NotePropertyName ServiceLevels -NotePropertyValue @(Get-SHIRServiceLevel $pipeline $PipelineSchedule)
        if ($report.ServiceLevels.State -contains 'Unknown') { $report.Gaps += 'Service levels' }
    }
    if ($IncludeNodeWorkload -or $NodeVMMap.psbase.Count) {
        Add-SHIRNodeEvidence $report $target $NodeVMMap $VMResourceGroup
    }
    if ($null -ne $Policy) {
        $checks = @(Test-SHIRPolicy $report $Policy -GuestVolumes $GuestVolumes)
        $report | Add-Member -NotePropertyName PolicyResults -NotePropertyValue $checks
        if ($checks.State -contains 'Unknown') { $report.Gaps += 'Policy evidence' }
    }
    if ($IncludeDependencies) {
        $map = Get-SHIRDependencyMap $ResourceGroupName $DataFactoryName $Context
        $report | Add-Member -NotePropertyName Dependencies -NotePropertyValue $map
        if ($map.Errors -or $map.Unresolved) { $report.Gaps += 'Factory references' }
    }
    $timeline = Get-SHIRTimeline $report $cache $VMCPUWarning $Context $IncludeActivityLog
    $report | Add-Member -NotePropertyName Timeline -NotePropertyValue $timeline
    if ($timeline.Errors) { $report.Gaps += 'Activity log' }
    $report.Complete = !$report.Gaps
    Add-SHIRComponentHealth $report $GuestMemoryFloorMB $GuestDiskFloorMB $GuestVolumes

    $nodeLimits = @($report.Nodes | Sort-Object Name | ForEach-Object { "$($_.Name):$($_.Limit)" })
    $comparisonKey = @(
        $CPUWarning, $VMCPUWarning, $QueueWarning, $GuestMemoryFloorMB, $GuestDiskFloorMB,
        $VMResourceGroup, $VMName, ($GuestVolumes -join ','), $nodeLimits
    ) | ConvertTo-Json -Compress
    $report | Add-Member -NotePropertyName ComparisonProfile -NotePropertyValue $comparisonKey
    if ($PSBoundParameters.ContainsKey('History')) {
        $History = @(Add-SHIRHistoryEvidence $report $History $BaselineDays $VMCPUWarning $QueueWarning)
    }
    if ($IncludeCapacityAnalysis -or $CostScenario) {
        $plan = Get-SHIRPlan -Report $report -History $History -Days $BaselineDays @options
        $report | Add-Member -NotePropertyName Plan -NotePropertyValue $plan
    }
    $report | Add-Member -NotePropertyName Findings -NotePropertyValue @(Get-SHIRFinding $report)
    if ($report.Requested.History) {
        $dashboard = Get-SHIRDashboard $report $History $BaselineDays
        $report | Add-Member -NotePropertyName Dashboard -NotePropertyValue $dashboard
    }
    if ($VMName -and $pipeline.Copies) {
        $windows = @(Get-SHIRCopyWindow $pipeline.Copies $cache -CPUWarning $VMCPUWarning)
        $report | Add-Member -NotePropertyName CopyWindows -NotePropertyValue $windows
    }
    if ($IncludeAudit) {
        $audit = @(Get-SHIRAudit $report $Context -FactoryGroupAlertsOnly:$FactoryGroupAlertsOnly)
        $report | Add-Member -NotePropertyName Audit -NotePropertyValue $audit
    }
    if ($pipeline) {
        $report | Add-Member -NotePropertyName Recovery -NotePropertyValue (Get-SHIRRecovery $pipeline)
        $report | Add-Member -NotePropertyName Contention -NotePropertyValue (Get-SHIRContention $report $cache)
    }
    $report | Add-Member -NotePropertyName Reliability -NotePropertyValue @(Get-SHIRScorecard $report $Objectives)
    $report | Add-Member -NotePropertyName Coverage -NotePropertyValue @(Get-SHIRCoverage $report $IncludeActivityLog)
    if ($FleetTargets) {
        $fleet = @(Get-SHIRFleetDashboard $report $FleetTargets $Context $MaxRuns $CPUWarning $VMCPUWarning $QueueWarning)
        $report | Add-Member -NotePropertyName Fleet -NotePropertyValue $fleet
    }
    $report | Add-Member -NotePropertyName CollectionMilliseconds -NotePropertyValue $clock.ElapsedMilliseconds
    $report
}

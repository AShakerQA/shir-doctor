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
        [string]$VMName, [string]$VMResourceGroup=$ResourceGroupName,
        [switch]$IncludeVM, [switch]$IncludeCapacityAnalysis, [switch]$IncludePipeline, [switch]$IncludeGuestMetrics,
        [guid]$WorkspaceId, [ValidateRange(1,5000)][int]$MaxRuns=100,
        [ValidateRange(1,168)][int]$LookbackHours=24, [datetime]$EndUtc=[datetime]::UtcNow,
        [ValidateRange(1,100)][int]$CPUWarning=85, [ValidateRange(1,100)][int]$VMCPUWarning=85,
        [ValidateRange(1,100000)][int]$QueueWarning=10, $Context=(Get-AzContext),
        [array]$History, [ValidateSet(7,30)][int]$BaselineDays=7,
        [ValidateRange(0,2147483647)][int]$GuestMemoryFloorMB=0, [ValidateRange(0,2147483647)][int]$GuestDiskFloorMB=0, [string[]]$GuestVolumes, [hashtable]$ActivityRoles=@{},
        [switch]$IncludeNodeWorkload, [hashtable]$NodeVMMap=@{}, [hashtable]$CostScenario,[array]$PipelineSchedule,[switch]$IncludeAudit,[hashtable]$Policy,[switch]$IncludeActivityLog,[switch]$IncludeDependencies,[hashtable]$Objectives,
        [array]$FleetTargets,[switch]$FactoryGroupAlertsOnly
    )
    if ($FactoryGroupAlertsOnly -and (!$IncludeAudit -or $FleetTargets -or [string]::IsNullOrWhiteSpace($ResourceGroupName))) {
        throw 'Factory group alert discovery requires audit and one explicit factory target.'
    }
    if (!$Context.Subscription.Id) { throw 'An Azure subscription context is required.' }
    if (($IncludeVM -or $IncludeGuestMetrics) -and !$VMName) { throw 'VMName is required for VM collection.' }
    if ($IncludeGuestMetrics -and (!$WorkspaceId -or $WorkspaceId -eq [guid]::Empty)) { throw 'Supply WorkspaceId for guest metrics.' }
    if (($GuestMemoryFloorMB -or $GuestDiskFloorMB) -and !$IncludeGuestMetrics) { throw "Thresholds require guest metrics." }
    if ($GuestDiskFloorMB -and (!$GuestVolumes -or @($GuestVolumes | Where-Object { $_ -cnotmatch "\A[A-Za-z]:\z" }).Count)) { throw "Specify Windows drive labels such as C:." }
    if ($ActivityRoles.psbase.Count -and !$IncludePipeline) { throw "Activity roles require pipeline collection" }
    Assert-SHIRRoleMap $ActivityRoles
    if ($null -ne $Policy) { Assert-SHIRPolicy $Policy }
    if ($null -ne $Objectives) { Assert-SHIRObjective $Objectives }
    if ($FleetTargets) { Assert-SHIRFleetTarget $FleetTargets "$ResourceGroupName/$DataFactoryName/$IntegrationRuntimeName" }
    $clock=[diagnostics.stopwatch]::StartNew()
    if ($PSBoundParameters.ContainsKey('History') -and $LookbackHours -ne 24) { throw 'Daily history requires 24 hours.' }
    $options=@{}
    foreach ($key in $CostScenario.psbase.Keys) {
        if ($key -notin 'CurrentHourlyRate','AlternativeHourlyRate','Currency','MonthlyHours') { throw 'Unexpected scenario field' }
        $options[$key]=$CostScenario[$key]
    }
    if ($CostScenario) { $null=Get-SHIRCost @options }
    $end = Get-SHIRMinute $EndUtc
    if ($PipelineSchedule) {
        if (!$IncludePipeline -or $LookbackHours -ne 24 -or $end.TimeOfDay.Ticks -or $end -gt [datetime]::UtcNow) { throw 'Schedule requires pipeline data for a completed UTC day.' }
        Assert-SHIRSchedule $PipelineSchedule
    }
    $target = @{
        ResourceGroupName=$ResourceGroupName; DataFactoryName=$DataFactoryName
        IntegrationRuntimeName=$IntegrationRuntimeName; LookbackHours=$LookbackHours; Context=$Context
    }
    $cache=@{}
    $report = Invoke-SHIRHealthReport @target -MinuteCache $cache -IncludeCapacityAnalysis:$IncludeCapacityAnalysis -EndUtc $end -VMName $VMName -VMResourceGroup $VMResourceGroup -CPUWarning $CPUWarning -VMCPUWarning $VMCPUWarning -QueueWarning $QueueWarning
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
            foreach ($signal in 'Disk','Memory') {
                $rows = @($guest.Counters | Where-Object Signal -EQ $signal)
                if (!$rows -or $rows.Sufficient -contains $false) { $gaps += "Guest $signal" }
            }
        }
        catch { $gaps += "Guest query failed ($(Get-SHIRFailureCode $_))" }
    }
    $report | Add-Member -NotePropertyName Schema -NotePropertyValue 2 -Force
    $report | Add-Member -NotePropertyMembers @{
        ModuleVersion=$ExecutionContext.SessionState.Module.Version.ToString()
        StartUtc=$end.AddHours(-$LookbackHours); VMName=$VMName; VMResourceGroup=$VMResourceGroup
        Pipeline=$pipeline; Guest=$guest; Gaps=$gaps; Complete=(!$gaps)
        Requested=@{Capacity=[bool]$IncludeCapacityAnalysis;History=$PSBoundParameters.ContainsKey("History");VM=[bool]$VMName;Pipeline=[bool]$IncludePipeline;Guest=[bool]$IncludeGuestMetrics}
    }
    if ($PipelineSchedule) {
        $report | Add-Member -NotePropertyName ServiceLevels -NotePropertyValue @(Get-SHIRServiceLevel $pipeline $PipelineSchedule)
        if ($report.ServiceLevels.State -contains 'Unknown') { $report.Gaps+='Service levels';$report.Complete=$false }
    }
    if ($IncludeNodeWorkload -or $NodeVMMap.psbase.Count) {
        $workloads=@(Get-SHIRNodeWorkload @target -Nodes $report.Nodes -End $end -NodeVMMap $NodeVMMap -VMResourceGroup $VMResourceGroup)
        $report.Requested.NodeWorkload=$true
        $report | Add-Member -NotePropertyName NodeWorkload -NotePropertyValue $workloads
        if (!$workloads -or $workloads.Verified -contains $false) { $report.Gaps+='Node workload' }
        foreach ($row in $workloads) {
            if ($row.VMName -and (!$row.VM.Power -or $row.VM.CPUSamples -lt 57*$LookbackHours -or
                @($row.VM.IO.Values | Where-Object { $_.Samples -lt 57*$LookbackHours }).Count -or
                @($row.VM.CollectionErrors | Where-Object { $_.Metric -ne 'Available Memory Bytes' }).Count)) {
                $report.Gaps+='Mapped node VM'
            }
        }
        $report.Complete=!$report.Gaps
    }
    if ($null -ne $Policy) {
        $checks=@(Test-SHIRPolicy $report $Policy -GuestVolumes $GuestVolumes)
        $report | Add-Member -NotePropertyName PolicyResults -NotePropertyValue $checks
        if ($checks.State -contains 'Unknown') { $report.Gaps+='Policy evidence';$report.Complete=$false }
    }
    if ($IncludeDependencies) {
        $map=Get-SHIRDependencyMap $ResourceGroupName $DataFactoryName $Context
        $report | Add-Member -NotePropertyName Dependencies -NotePropertyValue $map
        if ($map.Errors -or $map.Unresolved) { $report.Gaps+='Factory references';$report.Complete=$false }
    }
    $timeline=Get-SHIRTimeline $report $cache $VMCPUWarning $Context $IncludeActivityLog
    $report | Add-Member -NotePropertyName Timeline -NotePropertyValue $timeline
    if ($timeline.Errors) { $report.Gaps+='Activity log';$report.Complete=$false }
    Add-SHIRComponentHealth $report $GuestMemoryFloorMB $GuestDiskFloorMB $GuestVolumes
    $comparisonKey=@($CPUWarning,$VMCPUWarning,$QueueWarning,$GuestMemoryFloorMB,$GuestDiskFloorMB,$VMResourceGroup,$VMName,($GuestVolumes -join ','),@($report.Nodes | Sort-Object Name | ForEach-Object { "$($_.Name):$($_.Limit)" })) | ConvertTo-Json -Compress
    $report | Add-Member -NotePropertyName ComparisonProfile -NotePropertyValue $comparisonKey
    if ($PSBoundParameters.ContainsKey('History')) {
        $priorDays=@(foreach ($old in $History) {
            if ($old.Target -ne $report.Target -or $old.Runtime -ne $report.Runtime -or $old.Hours -ne 24) { continue }
            $age=($end-([datetimeoffset]$old.EndUtc).UtcDateTime).TotalDays
            if ($age -ge 1 -and $age -le $BaselineDays -and $age -eq [math]::Floor($age)) { $old }
        })
        $History=@($priorDays | Where-Object { $_.ComparisonProfile -eq $comparisonKey })
        $trend = @(Get-SHIRTrend $report $History -Days $BaselineDays)
        $report | Add-Member -NotePropertyName Trends -NotePropertyValue $trend
    }
    if ($IncludeCapacityAnalysis -or $CostScenario) {
        $plan=Get-SHIRPlan -Report $report -History $History -Days $BaselineDays @options
        $report | Add-Member -NotePropertyName Plan -NotePropertyValue $plan
    }
    $report | Add-Member -NotePropertyName Findings -NotePropertyValue @(Get-SHIRFinding $report)
    if ($PSBoundParameters.ContainsKey('History')) {
        $report | Add-Member -NotePropertyName Dashboard -NotePropertyValue (Get-SHIRDashboard $report $History $BaselineDays)
    }
    if ($VMName -and $pipeline.Copies) {
        $windows=@(Get-SHIRCopyWindow $pipeline.Copies $cache -CPUWarning $VMCPUWarning)
        $report | Add-Member -NotePropertyName CopyWindows -NotePropertyValue $windows
    }
    if ($IncludeAudit) { $report | Add-Member -NotePropertyName Audit -NotePropertyValue @(Get-SHIRAudit $report $Context -FactoryGroupAlertsOnly:$FactoryGroupAlertsOnly) }
    if ($report.Requested.History -and $IncludePipeline) {
        $report | Add-Member -NotePropertyName TransferAnomalies -NotePropertyValue @(Get-SHIRTransferAnomaly $report $History)
    }
    if ($report.Requested.History -and $IncludeCapacityAnalysis) {
        $report | Add-Member -NotePropertyName Outlook -NotePropertyValue @(Get-SHIROutlook $report $History $VMCPUWarning $QueueWarning)
    }
    if ($report.Requested.History) {
        $previous=$priorDays | Where-Object { ([datetimeoffset]$_.EndUtc).UtcDateTime -eq $end.AddDays(-1) } | Select-Object -First 1
        $report | Add-Member -NotePropertyName Drift -NotePropertyValue ([pscustomobject]@{
            HasPrevious=[bool]$previous;Changes=@(Get-SHIRDrift $report $previous)
        })
    }
    if ($pipeline) { $report | Add-Member -NotePropertyName Recovery -NotePropertyValue (Get-SHIRRecovery $pipeline) }
    if ($pipeline) { $report | Add-Member -NotePropertyName Contention -NotePropertyValue (Get-SHIRContention $report $cache) }
    $report | Add-Member -NotePropertyName Reliability -NotePropertyValue @(Get-SHIRScorecard $report $Objectives)
    $report | Add-Member -NotePropertyName Coverage -NotePropertyValue @(Get-SHIRCoverage $report $IncludeActivityLog)
    if ($FleetTargets) {
        $fleet=@(Get-SHIRFleetDashboard $report $FleetTargets $Context $MaxRuns $CPUWarning $VMCPUWarning $QueueWarning)
        $report | Add-Member -NotePropertyName Fleet -NotePropertyValue $fleet
    }
    $report | Add-Member -NotePropertyName CollectionMilliseconds -NotePropertyValue $clock.ElapsedMilliseconds
    $report
}

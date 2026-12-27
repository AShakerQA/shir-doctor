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
        $Context = (Get-SHIRAzContext),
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
    $end = Get-SHIRMinute $EndUtc
    $target = @{
        ResourceGroupName = $ResourceGroupName
        DataFactoryName = $DataFactoryName
        IntegrationRuntimeName = $IntegrationRuntimeName
        LookbackHours = $LookbackHours
        Context = $Context
    }
    if ($null -ne $GuestVolumes) {
        $GuestVolumes = @(Resolve-SHIRGuestVolume $GuestVolumes)
        $PSBoundParameters['GuestVolumes'] = $GuestVolumes
    }
    Assert-SHIRDailyRequest $target $PSBoundParameters $end

    $clock = [diagnostics.stopwatch]::StartNew()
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

    $report | Add-Member -NotePropertyName Schema -NotePropertyValue 2 -Force
    $report | Add-Member -NotePropertyMembers @{
        ModuleVersion   = $script:moduleMetadata.ModuleVersion
        StartUtc        = $end.AddHours(-$LookbackHours)
        VMName          = $VMName
        VMResourceGroup = $VMResourceGroup
        Pipeline        = $null
        Guest           = $null
        Gaps            = @($report.Assessment.Missing)
        Complete        = $false
        Requested       = @{
            Capacity = [bool]$IncludeCapacityAnalysis
            History  = $PSBoundParameters.ContainsKey("History")
            VM       = [bool]$VMName
            Pipeline = [bool]$IncludePipeline
            Guest    = [bool]$IncludeGuestMetrics
        }
    }

    if ($null -ne $Policy) {
        # Retain only the validated integer limits, independently of the result rows.
        $report.Requested.Policy = $true
        $report | Add-Member -NotePropertyName PolicyThresholds -NotePropertyValue $Policy.thresholds.Clone()
    }
    Add-SHIRSourceEvidence $report $target $ActivityRoles $MaxRuns $WorkspaceId
    Add-SHIRDailyCheck $report $target $PSBoundParameters $cache $VMCPUWarning $NodeVMMap

    # Collect audit rows before comparing configuration with yesterday.
    if ($IncludeAudit) {
        $audit = @(Get-SHIRAudit $report $Context -FactoryGroupAlertsOnly:$FactoryGroupAlertsOnly)
        $report | Add-Member -NotePropertyName Audit -NotePropertyValue $audit
    }

    $nodeLimits = @($report.Nodes | Sort-Object Name | ForEach-Object { "$($_.Name):$($_.Limit)" })
    $comparisonKey = @(
        $CPUWarning, $VMCPUWarning, $QueueWarning, $GuestMemoryFloorMB, $GuestDiskFloorMB,
        $VMResourceGroup, $VMName, ($GuestVolumes -join ','), $nodeLimits
    ) | ConvertTo-Json -Compress
    $report | Add-Member -NotePropertyName ComparisonProfile -NotePropertyValue $comparisonKey
    if ($report.Requested.History) {
        $History = @(Add-SHIRHistoryEvidence $report $History $BaselineDays $VMCPUWarning $QueueWarning)
    }
    if ($IncludeCapacityAnalysis -or $CostScenario) {
        $planOptions = $CostScenario ?? @{}
        $plan = Get-SHIRPlan -Report $report -History $History -Days $BaselineDays @planOptions
        $report | Add-Member -NotePropertyName Plan -NotePropertyValue $plan
    }
    $report | Add-Member -NotePropertyName Findings -NotePropertyValue @(Get-SHIRFinding $report)
    if ($report.Requested.History) {
        $dashboard = Get-SHIRDashboard $report $History $BaselineDays
        $report | Add-Member -NotePropertyName Dashboard -NotePropertyValue $dashboard
    }

    if ($VMName -and $report.Pipeline.Copies) {
        $windows = @(Get-SHIRCopyWindow $report.Pipeline.Copies $cache -CPUWarning $VMCPUWarning)
        $report | Add-Member -NotePropertyName CopyWindows -NotePropertyValue $windows
    }
    if ($report.Pipeline) {
        $report | Add-Member -NotePropertyName Recovery -NotePropertyValue (Get-SHIRRecovery $report.Pipeline)
        $report | Add-Member -NotePropertyName Contention -NotePropertyValue (Get-SHIRContention $report $cache)
    }

    $report | Add-Member -NotePropertyName Reliability -NotePropertyValue @(Get-SHIRScorecard $report $Objectives)
    $report | Add-Member -NotePropertyName Coverage -NotePropertyValue @(Get-SHIRCoverage $report $IncludeActivityLog)
    if ($FleetTargets) {
        $fleet = @(Get-SHIRFleetDashboard $report $FleetTargets $Context $MaxRuns $CPUWarning $VMCPUWarning $QueueWarning)
        $report | Add-Member -NotePropertyName Fleet -NotePropertyValue $fleet
    }
    $report | Add-Member -NotePropertyName Brief -NotePropertyValue (Get-SHIRBrief $report $History)
    $report | Add-Member -NotePropertyName CollectionMilliseconds -NotePropertyValue $clock.ElapsedMilliseconds
    $report
}

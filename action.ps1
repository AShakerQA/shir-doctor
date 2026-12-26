$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $env:GITHUB_ACTION_PATH 'SHIRDoctor/SHIRDoctor.psd1') -Force
$ctx = Get-AzContext
if (!$env:SHIR_SUB -or $ctx.Subscription.Id -ne $env:SHIR_SUB) { throw 'Check Azure login and subscription' }
if ($env:SHIR_MODE -notin 'Gate', 'Report') { throw 'Invalid mode' }
if ($env:SHIR_GATE -notin 'Critical', 'Warning') { throw 'Invalid severity' }
$extensions = @{Html = 'html'; Json = 'json'; Markdown = 'md' }
if ($env:SHIR_FORMAT -ne 'All' -and !$extensions.ContainsKey($env:SHIR_FORMAT)) { throw 'Invalid format' }
if ($env:SHIR_OUTPUT_DIRECTORY) {
    if ($env:SHIR_OUTPUT_DIRECTORY -cnotmatch '\A[a-zA-Z0-9_-]{1,80}\z') { throw 'Invalid directory name' }
    $directory = Join-Path $env:GITHUB_WORKSPACE $env:SHIR_OUTPUT_DIRECTORY
}
else { $directory = Join-Path $env:RUNNER_TEMP (New-Guid).ToString() }
$params = @{
    ResourceGroupName      = $env:SHIR_GROUP
    DataFactoryName        = $env:SHIR_FACTORY
    IntegrationRuntimeName = $env:SHIR_NAME
    Context                = $ctx
    VMName                 = $env:SHIR_VM
    VMCPUWarning           = [int]$env:SHIR_VM_CPU_WARNING
    LookbackHours          = [int]$env:SHIR_LOOKBACK_HOURS
    IncludePipeline        = [bool]::Parse($env:SHIR_INCLUDE_PIPELINES)
    IncludeGuestMetrics    = [bool]::Parse($env:SHIR_INCLUDE_GUEST_METRICS)
    MaxRuns                = [int]$env:SHIR_MAX_RUNS
}
if ($env:SHIR_WORKSPACE_ID) { $params.WorkspaceId = [guid]$env:SHIR_WORKSPACE_ID }
if ($env:SHIR_INCLUDE_CAPACITY) { $params.IncludeCapacityAnalysis = [bool]::Parse($env:SHIR_INCLUDE_CAPACITY) }
if ($env:SHIR_VM_GROUP) { $params.VMResourceGroup = $env:SHIR_VM_GROUP }
$strict = $env:SHIR_STRICT -and [bool]::Parse($env:SHIR_STRICT)
if ($env:SHIR_MEMORY_MB) { $params.GuestMemoryFloorMB = [int]$env:SHIR_MEMORY_MB }
if ($env:SHIR_DISK_MB) { $params.GuestDiskFloorMB = [int]$env:SHIR_DISK_MB }
if ($env:SHIR_VOLUMES) { $params.GuestVolumes = $env:SHIR_VOLUMES -split ", *" }
if ($env:SHIR_ROLES) {
    $roles = ConvertFrom-Json -InputObject $env:SHIR_ROLES -AsHashtable -NoEnumerate
    if ($roles -isnot [hashtable]) { throw "Activity roles must be an object" }
    $params.ActivityRoles = $roles
}
if ($env:SHIR_COST) {
    $scenario = ConvertFrom-Json -InputObject $env:SHIR_COST -AsHashtable -NoEnumerate
    if ($scenario -isnot [hashtable]) { throw 'Use a JSON object for cost assumptions' }
    $params.CostScenario = $scenario
}
if ($env:SHIR_NODE_STATS) { $params.IncludeNodeWorkload = [bool]::Parse($env:SHIR_NODE_STATS) }
if ($env:SHIR_NODE_MAP) {
    $map = ConvertFrom-Json -InputObject $env:SHIR_NODE_MAP -AsHashtable -NoEnumerate
    if ($map -isnot [hashtable]) { throw 'Use a JSON object for the node VM map' }
    $params.NodeVMMap = $map
}
$redact = $env:SHIR_REDACT -and [bool]::Parse($env:SHIR_REDACT)
if ($env:SHIR_HISTORY) {
    if ($redact) { throw 'Redacted exports cannot use detailed history.' }
    if ($env:SHIR_HISTORY -cnotmatch '\A[a-zA-Z0-9_-]{1,80}\z' -or $params.LookbackHours -ne 24) { throw 'Use a simple folder name and 24-hour history' }
    $historyPath = Join-Path $env:GITHUB_WORKSPACE $env:SHIR_HISTORY
    $folder = Get-Item -LiteralPath $historyPath -Force -ErrorAction Stop
    if ($folder.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Use a real history folder' }
    $params.EndUtc = [datetime]::UtcNow.Date
    $params.BaselineDays = [int]$env:SHIR_DAYS
    $params.History = @(Import-SHIRHistory $historyPath $params.EndUtc $params.BaselineDays)
}
if ($env:SHIR_FLEET) {
    $fleet = ConvertFrom-Json $env:SHIR_FLEET -AsHashtable -NoEnumerate
    if ($fleet -isnot [array] -or !$fleet.Count) { throw 'Use a nonempty fleet target array.' }
    $params.FleetTargets = $fleet
}
if ($env:SHIR_OBJECTIVES) {
    $objectives = ConvertFrom-Json $env:SHIR_OBJECTIVES -AsHashtable -NoEnumerate
    if ($objectives -isnot [hashtable]) { throw 'Use a JSON object for objectives.' }
    $params.Objectives = $objectives
}
if ($env:SHIR_POLICY) {
    $policy = ConvertFrom-Json $env:SHIR_POLICY -AsHashtable -NoEnumerate
    if ($policy -isnot [hashtable]) { throw 'Use a JSON object for policy.' }
    $params.Policy = $policy
}
if ($env:SHIR_DEPENDENCIES) { $params.IncludeDependencies = [bool]::Parse($env:SHIR_DEPENDENCIES) }
if ($env:SHIR_LOG) { $params.IncludeActivityLog = [bool]::Parse($env:SHIR_LOG) }
if ($env:SHIR_AUDIT) { $params.IncludeAudit = [bool]::Parse($env:SHIR_AUDIT) }
if ($env:SHIR_SCHEDULE) {
    $schedule = ConvertFrom-Json $env:SHIR_SCHEDULE -AsHashtable -NoEnumerate
    if ($schedule -isnot [array] -or !$schedule.Count) { throw 'Use a nonempty pipeline schedule array.' }
    $params.PipelineSchedule = $schedule
    $params.EndUtc = [datetime]::UtcNow.Date
}
if ($env:SHIR_FACTORY_ALERTS) { $params.FactoryGroupAlertsOnly = [bool]::Parse($env:SHIR_FACTORY_ALERTS) }
try { $report = Invoke-SHIRDailyReport @params }
catch { throw 'Daily report collection failed. Verify inputs and Azure read permissions.' }
$null = New-Item -ItemType Directory -Path $directory
foreach ($format in $extensions.Keys) {
    if ($env:SHIR_FORMAT -in 'All', $format) {
        Export-SHIRReport $report (Join-Path $directory "shir-doctor.$($extensions[$format])") $format -RedactIdentifiers:$redact
    }
}
if ($env:SHIR_HISTORY) { $null = Save-SHIRHistory $report $historyPath -KeepExisting }
$health = $report.Assessment.Health
$complete = $report.Complete.ToString().ToLowerInvariant()
@("directory=$directory", "health=$health", "complete=$complete") | Add-Content -LiteralPath $env:GITHUB_OUTPUT
@(
    "## SHIRDoctor $($report.ModuleVersion)"
    "Runtime and VM **$health** | Complete evidence **$complete**"
    ''
    "Nodes online: $(@($report.Nodes | Where-Object Status -EQ Online).Count) / $($report.Nodes.Count)"
    if (!$redact) {
        if ($report.VM) { "Peak VM CPU (%): $($report.VM.PeakCPU)" }
        if ($report.Pipeline) { "Factory failures: $($report.Pipeline.FactoryFailures) / $($report.Pipeline.FactoryRuns)" }
        if ($report.Dependencies) { "Factory references: $($report.Dependencies.Edges.Count), unresolved: $($report.Dependencies.Unresolved)" }
        if ($report.TransferAnomalies) { "Unusual transfer metrics: $($report.TransferAnomalies.Count)" }
        if ($report.Outlook) { "Forecasts with sufficient history: $(@($report.Outlook | Where-Object State -NE InsufficientEvidence).Count) / $($report.Outlook.Count)" }
        if ($report.Timeline) { "Timeline observations: $($report.Timeline.Events.Count)" }
        if ($report.Drift.HasPrevious) { "Observed configuration differences: $($report.Drift.Changes.Count)" }
        if ($report.Recovery) { "Observed recovered groups: $($report.Recovery.Recovered). Copies without attempt data: $($report.Recovery.CopiesWithoutAttempt)." }
        if ($null -ne $report.Contention.Peak) { "Peak overlapping copies: $($report.Contention.Peak), overlap seconds: $($report.Contention.OverlapSeconds)" }
        foreach ($score in $report.Reliability) { "- $($score.Signal) $($score.Good) / $($score.Total) ($($score.State))" }
        foreach ($signal in $report.Coverage) {
            if ($signal.NextCheck) { "- $($signal.Signal) $($signal.State). $($signal.NextCheck)" }
        }
        if ($report.Fleet) {
            "Fleet comparison: $($report.Fleet.Count) runtimes, $(@($report.Fleet | Where-Object Status -NE Collected).Count) incomplete, $(@($report.Fleet | Where-Object Health -EQ Critical).Count) critical. Gate covers the primary runtime."
        }
        foreach ($check in $report.PolicyResults) { "- $($check.Rule) $($check.State)" }
        foreach ($item in $report.Findings) { "- $($item.RuleId) $($item.Recommendation)" }
        foreach ($gap in $report.Gaps) { "- Missing: $gap" }
        foreach ($note in ($report.Assessment.Critical + $report.Assessment.Warnings + $report.Assessment.Cautions)) { "- $note" }
    }
) | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY
if ($env:SHIR_MODE -eq 'Gate' -and !(Test-SHIRGate $report -StrictTelemetry:$strict -FailOn $env:SHIR_GATE)) { throw 'Review health summary' }

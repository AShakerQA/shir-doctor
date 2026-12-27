$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $env:GITHUB_ACTION_PATH 'SHIRDoctor/SHIRDoctor.psd1') -Force

function Format-ActionText([string]$Value) {
    # The summary is GitHub Markdown. Keep each value on one line and neutralise markup.
    $line = $Value -replace '[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]', ' '
    if ($line.Length -gt 512) { $line = $line.Substring(0, 512) + '...' }
    [Net.WebUtility]::HtmlEncode($line) -replace '[\\\[\]`|*_~@#!:]', { "&#$([int][char]$_.Value);" }
}

function Format-ActionBrief($Brief) {
    if (!$Brief) { return }
    "Evidence confidence **$(Format-ActionText $Brief.Confidence)**"
    ''
    if ($Brief.Comparison -ceq 'Comparable') {
        'Compared with the preceding 24 hours. Resolved means the rule was no longer observed.'
        ''
        foreach ($name in 'New', 'Recurring', 'Resolved') {
            if ($Brief.$name) { "- **$name** $(Format-ActionText ($Brief.$name -join ', '))" }
        }
        foreach ($change in $Brief.Changes) { "- $(Format-ActionText $change)" }
    } else { 'Previous day unavailable or not comparable.' }
    ''
    foreach ($item in $Brief.Priorities | Select-Object -First 3) {
        "- **$(Format-ActionText $item.Level)** $(Format-ActionText $item.Title) - $(Format-ActionText $item.Action)"
    }
    ''
}

function ConvertTo-ActionFlag([string]$Value) {
    if ($Value -notmatch '\A(?:true|false)\z') { throw 'Expected a true or false action input.' }
    $Value -eq 'true'
}

function ConvertTo-ActionCount([string]$Value, [int]$Default, [int]$Minimum, [int]$Maximum) {
    if (!$Value) { return $Default }
    $count = 0
    if ($Value -cnotmatch '\A[0-9]{1,10}\z' -or ![int]::TryParse($Value, [ref]$count) -or
        $count -lt $Minimum -or $count -gt $Maximum) { throw 'Invalid numeric action input.' }
    $count
}

function Assert-ActionJsonKey([Text.Json.JsonElement]$Element) {
    if ($Element.ValueKind -eq 'Object') {
        $keys = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($property in $Element.EnumerateObject()) {
            if (!$keys.Add($property.Name)) { throw 'Duplicate key.' }
            Assert-ActionJsonKey $property.Value
        }
    }
    elseif ($Element.ValueKind -eq 'Array') {
        foreach ($item in $Element.EnumerateArray()) { Assert-ActionJsonKey $item }
    }
}

function ConvertFrom-ActionJson([string]$Value, [string]$Name) {
    # Check original keys before PowerShell collapses duplicate JSON properties.
    try {
        if ([Text.Encoding]::UTF8.GetByteCount($Value) -gt 65536) { throw 'Input too large.' }
        $limits = [Text.Json.JsonDocumentOptions]@{MaxDepth = 8}
        $document = [Text.Json.JsonDocument]::Parse($Value, $limits)
        try { Assert-ActionJsonKey $document.RootElement }
        finally { $document.Dispose() }
        $parsed = ConvertFrom-Json -InputObject $Value -AsHashtable -NoEnumerate -Depth 8 -ErrorAction Stop
    }
    catch { throw "Invalid JSON for $Name." }
    if ($Name -in 'FleetTargets', 'PipelineSchedule') {
        if ($parsed -isnot [array] -or !$parsed.Count) { throw "Use a nonempty array for $Name." }
    }
    elseif ($parsed -isnot [hashtable]) { throw "Use a JSON object for $Name." }
    return ,$parsed
}

$includeEmail = ConvertTo-ActionFlag ($env:SHIR_INCLUDE_EMAIL_REPORT ?? 'false')
$printStyle = $env:SHIR_PRINT_STYLE ?? 'Plain'
if ($printStyle -notmatch '\A(?:Plain|Branded)\z') { throw 'Invalid print style. Use Plain or Branded.' }
try { $ctx = Get-AzContext -ErrorAction Stop }
catch [System.Management.Automation.CommandNotFoundException] {
    throw 'Install Az.Accounts on the runner from your approved source and enable Azure PowerShell login.'
}
catch { throw 'Unable to read the Azure context. Check Az.Accounts and Azure PowerShell login.' }
if (!$env:SHIR_SUB -or $ctx.Subscription.Id -ne $env:SHIR_SUB) { throw 'Check Azure login and subscription' }
if ($env:SHIR_MODE -notin 'Gate', 'Report') { throw 'Invalid mode' }
if ($env:SHIR_GATE -notin 'Critical', 'Warning') { throw 'Invalid severity' }
$view = $env:SHIR_HTML_VIEW ?? 'Compact'
if ($view -notin 'Compact', 'Detailed') { throw 'Invalid HTML view. Use Compact or Detailed.' }
$extensions = @{Html = 'html'; Json = 'json'; Markdown = 'md' }
if ($env:SHIR_FORMAT -ne 'All' -and !$extensions.ContainsKey($env:SHIR_FORMAT)) { throw 'Invalid format' }
if ($env:SHIR_OUTPUT_DIRECTORY) {
    if ($env:SHIR_OUTPUT_DIRECTORY -cnotmatch '\A[a-zA-Z0-9_-]{1,80}\z') { throw 'Invalid directory name' }
    $directory = Join-Path $env:GITHUB_WORKSPACE $env:SHIR_OUTPUT_DIRECTORY
}
else { $directory = Join-Path $env:RUNNER_TEMP (New-Guid).ToString() }
if ($directory -match '[\r\n]') { throw 'Invalid report directory path.' }

$params = @{
    ResourceGroupName      = $env:SHIR_GROUP
    DataFactoryName        = $env:SHIR_FACTORY
    IntegrationRuntimeName = $env:SHIR_NAME
    Context                = $ctx
    VMName                 = $env:SHIR_VM
    VMCPUWarning           = ConvertTo-ActionCount $env:SHIR_VM_CPU_WARNING 85 1 100
    LookbackHours          = ConvertTo-ActionCount $env:SHIR_LOOKBACK_HOURS 24 1 168
    IncludePipeline        = ConvertTo-ActionFlag $env:SHIR_INCLUDE_PIPELINES
    IncludeGuestMetrics    = ConvertTo-ActionFlag $env:SHIR_INCLUDE_GUEST_METRICS
    MaxRuns                = ConvertTo-ActionCount $env:SHIR_MAX_RUNS 100 1 5000
}
if ($env:SHIR_WORKSPACE_ID) {
    $workspace = [guid]::Empty
    if (![guid]::TryParseExact($env:SHIR_WORKSPACE_ID, 'D', [ref]$workspace) -or $workspace -eq [guid]::Empty) {
        throw 'Invalid workspace ID.'
    }
    $params.WorkspaceId = $workspace
}
if ($null -ne $env:SHIR_INCLUDE_CAPACITY) { $params.IncludeCapacityAnalysis = ConvertTo-ActionFlag $env:SHIR_INCLUDE_CAPACITY }
if ($env:SHIR_VM_GROUP) { $params.VMResourceGroup = $env:SHIR_VM_GROUP }
$strict = ConvertTo-ActionFlag ($env:SHIR_STRICT ?? 'false')
if ($env:SHIR_MEMORY_MB) { $params.GuestMemoryFloorMB = ConvertTo-ActionCount $env:SHIR_MEMORY_MB 0 0 ([int]::MaxValue) }
if ($env:SHIR_DISK_MB) { $params.GuestDiskFloorMB = ConvertTo-ActionCount $env:SHIR_DISK_MB 0 0 ([int]::MaxValue) }
if ($env:SHIR_VOLUMES) {
    if ($env:SHIR_VOLUMES.Length -gt 256) { throw 'Too many guest volumes.' }
    $params.GuestVolumes = $env:SHIR_VOLUMES -split ', *'
    if ($params.GuestVolumes.Count -gt 26 -or @($params.GuestVolumes -cnotmatch '\A[A-Za-z]:\z').Count) {
        throw 'Specify Windows drive labels such as C:.'
    }
}

$jsonInputs = @{
    ActivityRoles    = $env:SHIR_ROLES
    CostScenario     = $env:SHIR_COST
    NodeVMMap        = $env:SHIR_NODE_MAP
    FleetTargets     = $env:SHIR_FLEET
    Objectives       = $env:SHIR_OBJECTIVES
    Policy           = $env:SHIR_POLICY
    PipelineSchedule = $env:SHIR_SCHEDULE
}
foreach ($name in $jsonInputs.Keys) {
    if (!$jsonInputs[$name]) { continue }
    $params[$name] = ConvertFrom-ActionJson $jsonInputs[$name] $name
}

if ($null -ne $env:SHIR_NODE_STATS) { $params.IncludeNodeWorkload = ConvertTo-ActionFlag $env:SHIR_NODE_STATS }
if ($params.PipelineSchedule) { $params.EndUtc = [datetime]::UtcNow.Date }
$redact = ConvertTo-ActionFlag ($env:SHIR_REDACT ?? 'false')
if ($env:SHIR_HISTORY) {
    if ($redact) { throw 'Redacted exports cannot use detailed history.' }
    if ($env:SHIR_HISTORY -cnotmatch '\A[a-zA-Z0-9_-]{1,80}\z' -or $params.LookbackHours -ne 24) { throw 'Use a simple folder name and 24-hour history' }
    $historyPath = Join-Path $env:GITHUB_WORKSPACE $env:SHIR_HISTORY
    $params.EndUtc = [datetime]::UtcNow.Date
    $params.BaselineDays = ConvertTo-ActionCount $env:SHIR_DAYS 7 7 30
    if ($params.BaselineDays -notin 7, 30) { throw 'Select 7 or 30 baseline days.' }
    try { $params.History = @(Import-SHIRHistory $historyPath $params.EndUtc $params.BaselineDays) }
    catch { throw 'Could not read trusted history.' }
}
if ($null -ne $env:SHIR_DEPENDENCIES) { $params.IncludeDependencies = ConvertTo-ActionFlag $env:SHIR_DEPENDENCIES }
if ($null -ne $env:SHIR_LOG) { $params.IncludeActivityLog = ConvertTo-ActionFlag $env:SHIR_LOG }
if ($null -ne $env:SHIR_AUDIT) { $params.IncludeAudit = ConvertTo-ActionFlag $env:SHIR_AUDIT }
if ($null -ne $env:SHIR_FACTORY_ALERTS) { $params.FactoryGroupAlertsOnly = ConvertTo-ActionFlag $env:SHIR_FACTORY_ALERTS }

try { $report = Invoke-SHIRDailyReport @params }
catch { throw 'Daily report collection failed. Verify inputs and Azure read permissions.' }

$null = New-Item -ItemType Directory -Path $directory
if (!$IsWindows) {
    [IO.File]::SetUnixFileMode($directory, [IO.UnixFileMode]'UserRead, UserWrite, UserExecute')
}
foreach ($format in $extensions.Keys) {
    if ($env:SHIR_FORMAT -in 'All', $format) {
        $path = Join-Path $directory "shir-doctor.$($extensions[$format])"
        Export-SHIRReport $report $path $format -RedactIdentifiers:$redact -View $view -PrintStyle $printStyle
    }
}
if ($includeEmail) {
    $path = Join-Path $directory 'shir-doctor-email.html'
    Export-SHIRReport $report $path -Format Email -RedactIdentifiers:$redact
}
if ($env:SHIR_HISTORY) {
    try { $null = Save-SHIRHistory $report $historyPath -KeepExisting }
    catch { throw 'Could not save trusted history.' }
}

$health = $report.Assessment.Health
if ($health -isnot [string] -or $health -cnotmatch '\A(?:Healthy|Warning|Critical|Unknown)\z' -or
    $report.Complete -isnot [bool]) { throw 'Unexpected action output.' }
foreach ($result in $report.PolicyResults) {
    if ($result.State -isnot [string] -or $result.State -cnotmatch '\A(?:Pass|Breach|Unknown)\z') { throw 'Unexpected action output.' }
}
function Format-ActionNumber($Value, [switch]$Seconds) {
    if ($Value -isnot [int] -and $Value -isnot [long] -and !($Seconds -and $Value -is [double])) {
        throw 'Unexpected action output.'
    }
    if (![double]::IsFinite($Value) -or $Value -lt 0) { throw 'Unexpected action output.' }
    $Value.ToString('0.#######', [cultureinfo]::InvariantCulture)
}

$complete = $report.Complete.ToString().ToLowerInvariant()
$pipeline = $report.Pipeline
$timing = $report.Contention
$pipelineReady = $pipeline.Incomplete -is [bool] -and !$pipeline.Incomplete
$timingReady = $pipelineReady -and $null -ne $timing.Peak -and $timing.Skipped -eq 0
# Build and validate all lines before writing. Unavailable observations stay unset.
$lines = @(
    "directory=$directory"
    "health=$health"
    "complete=$complete"
    if (!$redact) {
        if ($report.Brief) {
            $confidence = $report.Brief.Confidence
            if ($confidence -isnot [string] -or $confidence -cnotmatch '\A(?:Complete|Caution|Incomplete)\z') {
                throw 'Unexpected action output.'
            }
            "evidence-confidence=$confidence"
        }
        if ($report.PolicyResults) {
            "policy-breaches=$(@($report.PolicyResults | Where-Object State -EQ Breach).Count)"
        }
        if ($pipelineReady) {
            "factory-failures=$(Format-ActionNumber $pipeline.FactoryFailures)"
            "successful-copies=$(Format-ActionNumber $pipeline.SuccessfulCopies)"
            "failed-copies=$(Format-ActionNumber $pipeline.FailedCopies)"
            if ($timingReady) {
                $peak = Format-ActionNumber $timing.Peak
                $overlap = Format-ActionNumber $timing.OverlapSeconds -Seconds
                "peak-concurrent-copies=$peak"
                "overlap-seconds=$overlap"
            }
        }
    }
)
$lines | Add-Content -LiteralPath $env:GITHUB_OUTPUT
@(
    "## SHIRDoctor $($report.ModuleVersion)"
    "Runtime and VM **$health** | Complete evidence **$complete**"
    ''
    if (!$redact) {
        Format-ActionBrief $report.Brief
        '<details><summary>Collected evidence</summary>'
        ''
    }
    if (!$report.Nodes -or $report.Assessment.Missing -contains 'Node status') { 'Online node count unavailable.' }
    else { "Nodes online: $(@($report.Nodes | Where-Object { $_.Status -is [string] -and 'Online'.Equals($_.Status, [StringComparison]::OrdinalIgnoreCase) }).Count) / $($report.Nodes.Count)" }
    if (!$redact) {
        if ($report.VM) { "Peak VM CPU (%): $($report.VM.PeakCPU)" }
        if ($report.Pipeline) { "Factory failures: $($report.Pipeline.FactoryFailures) / $($report.Pipeline.FactoryRuns)" }
        if ($report.Dependencies) { "Factory references: $($report.Dependencies.Edges.Count), unresolved: $($report.Dependencies.Unresolved)" }
        if ($report.TransferAnomalies) { "Unusual transfer metrics: $($report.TransferAnomalies.Count)" }
        if ($report.Outlook) { "Forecasts with sufficient history: $(@($report.Outlook | Where-Object State -NE InsufficientEvidence).Count) / $($report.Outlook.Count)" }
        if ($report.Timeline) { "Timeline observations: $($report.Timeline.Events.Count)" }
        if ($report.Drift.HasPrevious) { "Observed configuration differences: $($report.Drift.Changes.Count)" }
        if ($report.Recovery) { "Observed recovered groups: $($report.Recovery.Recovered). Copies without attempt data: $($report.Recovery.CopiesWithoutAttempt)." }
        if ($timingReady) { "Peak overlapping copies: $peak, overlap seconds: $overlap" }
        elseif ($timing.Skipped -or $pipeline.Incomplete) { 'Copy overlap unavailable because pipeline or timing evidence is incomplete.' }
        foreach ($score in $report.Reliability) { "- $(Format-ActionText $score.Signal) $($score.Good) / $($score.Total) ($(Format-ActionText $score.State))" }
        foreach ($signal in $report.Coverage) {
            if ($signal.NextCheck) { "- $(Format-ActionText $signal.Signal) $(Format-ActionText $signal.State). $(Format-ActionText $signal.NextCheck)" }
        }
        if ($report.Fleet) {
            "Fleet comparison: $($report.Fleet.Count) runtimes, $(@($report.Fleet | Where-Object Status -NE Collected).Count) incomplete, $(@($report.Fleet | Where-Object Health -EQ Critical).Count) critical. Gate covers the primary runtime."
        }
        foreach ($check in $report.PolicyResults) { "- $(Format-ActionText $check.Rule) $($check.State)" }
        if ($report.Findings) { "- Rules observed: $(Format-ActionText ($report.Findings.RuleId -join ', '))" }
        foreach ($gap in $report.Gaps) { "- Missing: $(Format-ActionText $gap)" }
        ''
        '</details>'
    }
) | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY
if ($env:SHIR_MODE -eq 'Gate' -and !(Test-SHIRGate $report -StrictTelemetry:$strict -FailOn $env:SHIR_GATE)) { throw 'Review health summary' }

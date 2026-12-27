Describe 'Action runner boundaries' {
    It 'rejects unsafe inputs without echoing values or history errors' {
        $root = Split-Path $PSScriptRoot
        $null = New-Item "$TestDrive/SHIRDoctor" -ItemType Directory
        "@{RootModule='mock.psm1';ModuleVersion='1.0.0'}" | Set-Content "$TestDrive/SHIRDoctor/SHIRDoctor.psd1"
        @'
function Get-AzContext {
    $global:contextRead = $true
    @{Subscription = @{Id = 'demo'}}
}
function Import-SHIRHistory { throw 'private-canary' }
function Invoke-SHIRDailyReport {
    $health = $env:SHIR_TEST_HEALTH ?? 'Healthy'
    $policy = $env:SHIR_TEST_POLICY ?? 'Pass'
    $brief = @{Confidence=($env:SHIR_TEST_CONFIDENCE ?? 'Complete')}
    $pipeline = @{Incomplete=$false; FactoryFailures=0; SuccessfulCopies=2; FailedCopies=0}
    if ($env:SHIR_TEST_PARTIAL) { $pipeline.Incomplete = $true }
    if ($env:SHIR_TEST_COUNT) { $pipeline.FailedCopies = $env:SHIR_TEST_COUNT }
    $timing = @{Peak=2; Skipped=0; OverlapSeconds=0.125}
    if ($env:SHIR_TEST_MISSING_TIME) { $timing.Skipped = 1 }
    if ($env:SHIR_TEST_TIME) { $timing.OverlapSeconds = [double]::NaN }
    @{Brief=$brief; Pipeline=$pipeline; Contention=$timing; Complete=$true; Assessment=@{Health=$health; Critical=@(); Warnings=@(); Cautions=@()}; PolicyResults=@(@{State=$policy})}
}
function Export-SHIRReport($report,$path,$format) { Set-Content -LiteralPath $path -Value $format }
'@ | Set-Content "$TestDrive/SHIRDoctor/mock.psm1"
        @'
$ErrorActionPreference = 'Stop'
Get-ChildItem Env:SHIR_* | Remove-Item
$env:GITHUB_ACTION_PATH = $env:GITHUB_WORKSPACE = $env:RUNNER_TEMP = $PSScriptRoot
$env:GITHUB_OUTPUT = "$PSScriptRoot/outputs"
$env:GITHUB_STEP_SUMMARY = "$PSScriptRoot/summary"
$env:SHIR_SUB = 'demo'
$env:SHIR_MODE = 'Report'
$env:SHIR_GATE = 'Critical'
$env:SHIR_FORMAT = 'Json'
$env:SHIR_INCLUDE_PIPELINES = $env:SHIR_INCLUDE_GUEST_METRICS = 'false'
$entry = $args[0]
function Test-Rejection($Key, $Value, $Expected) {
    Set-Item "Env:$Key" $Value
    try { & $entry }
    catch {
        if ($_.Exception.Message -notlike $Expected -or $_.Exception.Message -like '*private-canary*') {
            throw "Unexpected error for $Key"
        }
        return
    }
    finally { Remove-Item "Env:$Key" }
    throw "Expected rejection for $Key"
}
Test-Rejection SHIR_PRINT_STYLE "Branded`nprivate-canary" '*Invalid print style*'
Test-Rejection SHIR_PRINT_STYLE "Plain`n" '*Invalid print style*'
Test-Rejection SHIR_INCLUDE_EMAIL_REPORT "true`nprivate-canary" '*true or false*'
Test-Rejection SHIR_INCLUDE_EMAIL_REPORT '1' '*true or false*'
if ($global:contextRead) { throw 'Read Azure context before validating report options' }
Test-Rejection SHIR_LOOKBACK_HOURS '1.5' '*numeric*'
Test-Rejection SHIR_MAX_RUNS 'private-canary' '*numeric*'
Test-Rejection SHIR_HTML_VIEW 'private-canary' '*Invalid HTML view*'
Test-Rejection SHIR_WORKSPACE_ID 'private-canary' '*workspace ID*'
Test-Rejection SHIR_REDACT 'private-canary' '*true or false*'
Test-Rejection SHIR_VOLUMES 'C:,' '*drive labels*'
Test-Rejection SHIR_HISTORY 'snapshots' '*trusted history*'
Test-Rejection SHIR_SCHEDULE '[{"name":"A","name":"B"}]' 'Invalid JSON for PipelineSchedule.'
Test-Rejection SHIR_POLICY '{"thresholds":{"A":2,"a":3}}' 'Invalid JSON for Policy.'
Test-Rejection SHIR_COST ('{"a":"' + ('文' * 22000) + '"}') 'Invalid JSON for CostScenario.'
Test-Rejection SHIR_NODE_MAP ('{"a":' + ('[' * 10) + (']' * 10) + '}') 'Invalid JSON for NodeVMMap.'
Test-Rejection SHIR_TEST_HEALTH "Healthy$([char]0x200b)" '*Unexpected action output*'
Test-Rejection SHIR_TEST_POLICY "Pass$([char]0x2066)" '*Unexpected action output*'
Test-Rejection SHIR_TEST_CONFIDENCE "Complete`nhealth=Healthy" '*Unexpected action output*'
Test-Rejection SHIR_TEST_COUNT "0`nhealth=Healthy" '*Unexpected action output*'
Test-Rejection SHIR_TEST_TIME 'invalid' '*Unexpected action output*'
Test-Rejection RUNNER_TEMP "$PSScriptRoot`nbad" '*directory path*'
if (Test-Path $env:GITHUB_OUTPUT) { throw 'Unexpected output' }
[cultureinfo]::CurrentCulture = [cultureinfo]'fr-FR'
$env:SHIR_OUTPUT_DIRECTORY = 'reports'
$env:SHIR_INCLUDE_EMAIL_REPORT = 'false'
& $entry
$env:SHIR_OUTPUT_DIRECTORY = 'skipped'
$env:GITHUB_OUTPUT = "$PSScriptRoot/skipped-outputs"
$env:GITHUB_STEP_SUMMARY = "$PSScriptRoot/skipped-summary"
$env:SHIR_TEST_MISSING_TIME = 'true'
& $entry
Remove-Item Env:SHIR_TEST_MISSING_TIME
$env:GITHUB_STEP_SUMMARY = "$PSScriptRoot/partial-summary"
$env:SHIR_OUTPUT_DIRECTORY = 'partial'
$env:GITHUB_OUTPUT = "$PSScriptRoot/partial-outputs"
$env:SHIR_TEST_PARTIAL = 'true'
& $entry
'@ | Set-Content "$TestDrive/runner.ps1"
        $log = & pwsh -NoProfile -File "$TestDrive/runner.ps1" "$root/action.ps1" 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 0 -Because $log
        $log | Should -Not -Match 'private-canary'
        Get-Content "$TestDrive/partial-outputs" -Raw | Should -Not -Match 'factory-failures=|copies=|overlap-seconds='
        Get-Content "$TestDrive/skipped-outputs" -Raw | Should -Not -Match 'peak-concurrent-copies=|overlap-seconds='
        foreach ($case in 'partial','skipped') {
            $summary = Get-Content "$TestDrive/$case-summary" -Raw
            $summary | Should -Not -Match 'Peak overlapping copies|overlap seconds'
            $summary | Should -Match 'Copy overlap unavailable'
        }
        Get-Content "$TestDrive/summary" -Raw | Should -Match 'Peak overlapping copies: 2, overlap seconds: 0.125'
        Get-Content "$TestDrive/summary" -Raw | Should -Match 'Online node count unavailable'
        $lines = Get-Content "$TestDrive/outputs"
        $lines | Should -Contain 'overlap-seconds=0.125'
        $lines | Should -Contain 'peak-concurrent-copies=2'
        $lines | Should -Contain 'factory-failures=0'
        $lines | Should -Contain 'failed-copies=0'
        $lines | Should -Contain 'successful-copies=2'
        $lines | Should -Contain 'evidence-confidence=Complete'
        "$TestDrive/reports/shir-doctor-email.html" | Should -Not -Exist
        if (!$IsWindows) {
            $mode = [IO.File]::GetUnixFileMode("$TestDrive/reports")
            $mode | Should -Be ([IO.UnixFileMode]'UserRead, UserWrite, UserExecute')
        }
    }

    It 'enforces exact schedule keys and bounds daily work' {
        $entry = @{name='demo'; expectedRuns=1; DeadlineUtc='12:00'}
        { Get-SHIRServiceLevel $null @($entry) } | Should -Throw '*Unknown schedule option*'
        { Get-SHIRServiceLevel $null (@($entry) * 501) } | Should -Throw '*500*'
    }
}

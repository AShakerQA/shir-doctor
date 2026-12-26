Describe 'Offline daily action' {
    It 'separates delivery and archive while flagging unreliable host readings' {
        $root=Split-Path $PSScriptRoot
        Copy-Item "$root/SHIRDoctor" $TestDrive -Recurse
        Copy-Item "$root/action.ps1" $TestDrive
        @'
$ErrorActionPreference='Stop'
Get-ChildItem Env:SHIR_* | Remove-Item
$env:GITHUB_WORKSPACE=$env:GITHUB_ACTION_PATH=$PSScriptRoot
$env:GITHUB_OUTPUT="$PSScriptRoot/outputs"
$env:GITHUB_STEP_SUMMARY="$PSScriptRoot/summary"
$env:SHIR_SUB='demo'
$env:SHIR_FLEET='[{"group":"rg","factory":"secondary","runtime":"other"}]'
$env:SHIR_POLICY='{"thresholds":{"minimumOnlineNodes":2}}'
$env:SHIR_OBJECTIVES='{"DeliverySuccess":99}'
$env:SHIR_MODE='Report'
$env:SHIR_GATE='Critical'
$env:SHIR_FORMAT='All'
$env:SHIR_HTML_VIEW='Detailed'
$env:SHIR_PRINT_STYLE='Branded'
$env:SHIR_INCLUDE_EMAIL_REPORT='true'
$env:SHIR_OUTPUT_DIRECTORY='reports'
$env:SHIR_GROUP='rg'
$env:SHIR_FACTORY='factory'
$env:SHIR_NAME='ir'
$env:SHIR_VM='vm'
$env:SHIR_VM_CPU_WARNING='85'
$env:SHIR_LOOKBACK_HOURS='1'
$env:SHIR_MAX_RUNS='100'
$env:SHIR_INCLUDE_PIPELINES=$env:SHIR_INCLUDE_CAPACITY=$env:SHIR_NODE_STATS='true'
$env:SHIR_INCLUDE_GUEST_METRICS='false'
$env:SHIR_ROLES='{"send":"Delivery","save":"Archive"}'
$env:SHIR_NODE_MAP='{"WORKER":"vm"}'
$env:SHIR_COST='{"CurrentHourlyRate":0.4,"AlternativeHourlyRate":0.3,"Currency":"GBP"}'
function global:Get-AzContext { @{Subscription=@{Id='demo'}} }
function global:Get-AzDataFactoryV2IntegrationRuntime { @{Nodes=@([pscustomobject]@{NodeName='worker';Status='Online';Version='5'})} }
function global:Get-AzDataFactoryV2IntegrationRuntimeMetric { @{Nodes=@([pscustomobject]@{NodeName='worker';ConcurrentJobsRunning=1;ConcurrentJobsLimit=4})} }
function global:Get-AzVM { @{Statuses=@([pscustomobject]@{Code='PowerState/running'})} }
function global:Get-AzMetric {
    param($MetricName,$StartTime)
    foreach ($name in $MetricName) {
        $value=switch ($name) {
            'IntegrationRuntimeCpuPercentage' {50}
            'IntegrationRuntimeAvailableNodeNumber' {1}
            'Percentage CPU' {19}
            'Available Memory Bytes' {9000000000}
            default {0}
        }
        [pscustomobject]@{Name=$name;Data=@(foreach ($i in 0..59) {
            [pscustomobject]@{TimeStamp=$StartTime.AddMinutes($i);Average=$value;Total=1}
        })}
    }
}
function global:Get-AzDataFactoryV2PipelineRun { [pscustomobject]@{RunId='demo';PipelineName='p';Status='Succeeded'} }
function global:Get-AzDataFactoryV2ActivityRun {
    foreach ($n in 'send','save') {
        [pscustomobject]@{ActivityName=$n;ActivityType='Copy';Status='Succeeded'
            Output=@{effectiveIntegrationRuntime='ir';dataWritten=100;copyDuration=10;secret='do-not-export'}}
    }
}
function global:Invoke-RestMethod { $global:sent=$true; throw 'Unexpected request' }
function global:Invoke-WebRequest { $global:sent=$true; throw 'Unexpected request' }
& "$PSScriptRoot/action.ps1"
$env:SHIR_REDACT='true'
$env:GITHUB_OUTPUT="$PSScriptRoot/safe-outputs"
$env:SHIR_OUTPUT_DIRECTORY='safe'
$env:GITHUB_STEP_SUMMARY="$PSScriptRoot/safe-summary"
& "$PSScriptRoot/action.ps1"
if ($global:sent) { throw 'Unexpected outbound request' }
'@ | Set-Content "$TestDrive/run.ps1"
        $log=& pwsh -NoProfile -NonInteractive -File "$TestDrive/run.ps1" 2>&1
        $LASTEXITCODE | Should -Be 0 -Because "$log"
        $safe=Get-Content "$TestDrive/safe/shir-doctor.json" -Raw | ConvertFrom-Json
        $safe.SuccessfulCopies | Should -Be 2
        $safe.Complete | Should -BeFalse
        $safe.Health | Should -Be Warning
        foreach ($name in 'safe/shir-doctor.html','safe/shir-doctor-email.html','safe/shir-doctor.json','safe/shir-doctor.md','safe-summary') {
            Get-Content "$TestDrive/$name" -Raw | Should -Not -Match 'worker|secondary|do-not-export|SHIR003|send|save|Priorities|Evidence confidence'
        }
        $email = Get-Content "$TestDrive/reports/shir-doctor-email.html" -Raw
        $email | Should -Match 'Delivery'
        $email | Should -Match '100 B'
        $email | Should -Not -Match 'do-not-export|<script|<details|<svg'
        $aggregate = Get-Content "$TestDrive/safe/shir-doctor-email.html" -Raw
        $aggregate | Should -Match 'Warning'
        $aggregate | Should -Not -Match 'Delivery|100 B'
        if (!$IsWindows) {
            foreach ($directory in 'reports', 'safe') {
                $mode = [IO.File]::GetUnixFileMode("$TestDrive/$directory/shir-doctor-email.html")
                $mode | Should -Be ([IO.UnixFileMode]'UserRead, UserWrite')
            }
        }
        $json=Get-Content "$TestDrive/reports/shir-doctor.json" -Raw
        Test-Json -Json $json -SchemaFile "$TestDrive/SHIRDoctor/daily.schema.json" | Should -BeTrue
        $r=$json | ConvertFrom-Json
        ($r.Reliability | Where-Object Signal -EQ DeliverySuccess).State | Should -Be Met
        ($r.Coverage | Where-Object Signal -EQ AvailableMemory).State | Should -Be Unreliable
        Get-Content "$TestDrive/summary" -Raw | Should -Match "CpuPercentage Unreliable"
        $r.Fleet.Count | Should -Be 2
        $r.Fleet[1].Target | Should -Be 'rg/secondary/other'
        $r.Fleet[1].Copies | Should -Be 0
        $dashboard = Get-Content "$TestDrive/reports/shir-doctor.html" -Raw
        $dashboard | Should -Match 'Fleet comparison'
        $dashboard | Should -Match '<details open>'
        $dashboard | Should -Match 'print-color-adjust:\s*exact'
        Get-Content "$TestDrive/summary" -Raw | Should -Not -Match 'secondary'
        $summary = Get-Content "$TestDrive/summary" -Raw
        $r.Brief.Confidence | Should -Be Incomplete
        $r.Brief.Comparison | Should -Be Unavailable
        $r.Brief.Priorities[0].Title | Should -Be 'Monitoring policy breached'
        foreach ($surface in $email, $dashboard, $summary) {
            $surface | Should -Match 'Evidence confidence'
            foreach ($item in $r.Brief.Priorities) {
                [Net.WebUtility]::HtmlDecode($surface) | Should -Match ([regex]::Escape($item.Title))
            }
        }
        $r.PolicyResults[0].State | Should -Be Breach
        $r.Findings.RuleId | Should -Contain SHIR003
        $r.Capacity.State | Should -Be Unknown
        $r.Plan.EstimatedMonthlyCost.Difference | Should -Be 73
        $r.NodeWorkload[0].VMName | Should -Be vm
        $r.CopyWindows.Count | Should -Be 2
        $json | Should -Not -Match "MinuteCache"
        $r.Pipeline.Journeys[0].State | Should -Be BothSucceeded
        $r.Pipeline.FactoryRuns | Should -Be 1
        $r.Pipeline.Copies.Role | Should -Be @('Delivery','Archive')
        $lines = Get-Content "$TestDrive/outputs"
        $lines | Should -Contain 'evidence-confidence=Incomplete'
        $lines | Should -Contain 'policy-breaches=1'
        $lines | Should -Contain 'successful-copies=2'
        $lines | Should -Contain 'failed-copies=0'
        $lines | Should -Contain 'factory-failures=0'
        $lines -match '^(overlap-seconds|peak-concurrent-copies)=' | Should -BeNullOrEmpty
        $safeLines = Get-Content "$TestDrive/safe-outputs"
        $safeLines.Count | Should -Be 3
        $safeLines -notmatch '^(directory|health|complete)=' | Should -BeNullOrEmpty
        Get-Content "$TestDrive/outputs" | Should -Contain 'complete=false'
        Get-Content "$TestDrive/outputs" | Should -Contain 'health=Warning'
        Get-Content "$TestDrive/summary" -Raw | Should -Match 'SHIR003'
        foreach ($extension in 'html','json','md') {
            Get-Content "$TestDrive/reports/shir-doctor.$extension" -Raw | Should -Not -Match 'do-not-export'
        }
    }
    It 'rejects invalid roles before collecting telemetry' {
        { Invoke-SHIRDailyReport rg factory ir -Context @{Subscription=@{Id='demo'}} -IncludePipeline -ActivityRoles @{send='bad'} } | Should -Throw '*Invalid activity role*'
    }
}

Describe 'Action mapping validation' {
    It 'rejects ambiguous node mappings before querying Azure' {
        $map='{"WORKER":"one","worker":"two"}' | ConvertFrom-Json -AsHashtable
        { Get-SHIRNodeWorkload rg factory ir -Nodes @([pscustomobject]@{Name='worker'}) -Context @{} -NodeVMMap $map } | Should -Throw '*Ambiguous node mapping*'
    }
}

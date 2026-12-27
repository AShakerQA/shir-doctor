# Invoked in a clean process by verify.ps1 after staging. Only synthetic Azure responses are used.
param([Parameter(Mandatory)][string]$Package)
$ErrorActionPreference = 'Stop'
$env:PSModulePath = "$PSHOME/Modules"
Get-ChildItem Env:SHIR_* | Remove-Item
$work = [IO.Directory]::CreateTempSubdirectory('shir-action-')
try {
    Copy-Item -LiteralPath $Package -Destination (Join-Path $work.FullName SHIRDoctor) -Recurse
    $env:GITHUB_WORKSPACE = $env:GITHUB_ACTION_PATH = $work.FullName
    $env:SHIR_SUB = 'demo'
    $env:SHIR_GROUP = 'rg'
    $env:SHIR_FACTORY = 'factory'
    $env:SHIR_NAME = 'ir'
    $env:SHIR_MODE = 'Gate'
    $env:SHIR_STRICT = 'true'
    $env:SHIR_GATE = 'Critical'
    $env:SHIR_LOOKBACK_HOURS = '1'
    $env:SHIR_FORMAT = 'Json'
    $env:SHIR_INCLUDE_PIPELINES = 'true'
    $env:SHIR_INCLUDE_GUEST_METRICS = 'false'
    $env:SHIR_POLICY = '{"thresholds":{"maximumQueueSeconds":30}}'
    $env:SHIR_ROLES = '{"write":"Delivery"}'
    $env:SHIR_OBJECTIVES = '{"DeliverySuccess":100}'

    function Get-AzContext { @{Subscription=@{Id='demo'}} }
    function Get-AzDataFactoryV2IntegrationRuntime {
        @{Nodes=@(@{NodeName='worker'; Status='Online'; Version='5'})}
    }
    function Get-AzDataFactoryV2IntegrationRuntimeMetric {
        @{Nodes=@(@{NodeName='worker'; ConcurrentJobsRunning=1; ConcurrentJobsLimit=4})}
    }
    function Get-AzMetric($MetricName, $StartTime) {
        $data = @(foreach ($i in 0..59) {
            $value = switch ($MetricName) {
                IntegrationRuntimeCpuPercentage { 11 + $i%2 }
                IntegrationRuntimeAvailableMemory { 2GB }
                default { 1 }
            }
            @{TimeStamp=$StartTime.AddMinutes($i); Average=$value}
        })
        [pscustomobject]@{Name=$MetricName; Data=$data}
    }
    function Get-AzDataFactoryV2PipelineRun($LastUpdatedBefore) {
        $scenario.End = $LastUpdatedBefore
        [pscustomobject]@{
            RunId='r'; PipelineName='send'; Status='InProgress'
            RunStart=$LastUpdatedBefore.AddHours(-1); RunEnd=$null; LastUpdated=$LastUpdatedBefore.AddMinutes(-10)
        }
    }
    function Get-AzDataFactoryV2ActivityRun($RunStartedBefore) {
        if ($RunStartedBefore -ne $scenario.End) { throw 'Unexpected activity window' }
        $start = $RunStartedBefore.AddMinutes($scenario.Offset)
        [pscustomobject]@{
            ActivityType='Copy'; ActivityName='write'; Status='Succeeded'; ActivityRunId='a'
            PipelineRunId='r'; PipelineName='send'; ActivityRunStart=$start; ActivityRunEnd=$start.AddMinutes(5)
            Output=@{effectiveIntegrationRuntime='ir'; dataWritten=100; filesWritten=1; copyDuration=30; durationInQueue=@{integrationRuntimeQueue=30}}
        }
    }
    foreach ($scenario in @(
        @{Name='inside'; Offset=-30; Allow=$true}
        @{Name='cutoff'; Offset=0; Allow=$false}
        @{Name='after'; Offset=1; Allow=$false}
    )) {
        $name = $scenario.Name
        $env:SHIR_OUTPUT_DIRECTORY = $name
        $env:GITHUB_OUTPUT = Join-Path $work.FullName "$name.out"
        $env:GITHUB_STEP_SUMMARY = Join-Path $work.FullName "$name.md"
        $passed = $true
        try { & "$PSScriptRoot/../../action.ps1" }
        catch {
            if ($_.Exception.Message -ne 'Review health summary') { throw }
            $passed = $false
        }
        $day = Get-Content (Join-Path $work.FullName "$name/shir-doctor.json") -Raw | ConvertFrom-Json
        $outputs = Get-Content -LiteralPath $env:GITHUB_OUTPUT
        $delivery = ($day.Reliability | Where-Object Signal -EQ DeliverySuccess).State
        $expected = [int]$scenario.Allow
        # An incomplete inspection must withhold the Action output altogether.
        $copyOutput = @($outputs -like 'successful-copies=*')
        if ($passed -ne $scenario.Allow -or $day.Complete -ne $scenario.Allow -or
            $day.Pipeline.SuccessfulCopies -ne $expected -or $copyOutput.Count -ne $expected -or
            ($scenario.Allow -and $copyOutput[0] -ne 'successful-copies=1') -or
            $delivery -ne @('Unknown','Met')[$expected] -or $day.PolicyResults[0].State -ne @('Unknown','Pass')[$expected]) {
            throw "Packaged Action returned inconsistent evidence for $name."
        }
    }
}
finally { $work.Delete($true) }

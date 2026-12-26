#Requires -Version 7.4
<#
.SYNOPSIS
Measure daily collection, gate and four local exports without Azure or credentials.
.DESCRIPTION
Use a fresh pwsh process for each comparison. The first iteration warms up the
module. AllocatedMiB counts cumulative managed allocations per measured iteration,
including reclaimed memory. ProcessPeakMiB is the process high-water mark including
warmup and fixtures. Reads count adapter calls, excluding SDK paging and retries.
.EXAMPLE
pwsh -NoProfile -File ./examples/daily-benchmark.ps1 -Hours 24 -Iterations 3
#>
param(
    [ValidateRange(1, 168)][int]$Hours = 24,
    [ValidateRange(1, 20)][int]$Iterations = 3
)
$ErrorActionPreference = 'Stop'
$module = Import-Module "$PSScriptRoot/../SHIRDoctor/SHIRDoctor.psd1" -Scope Local -PassThru
& $module {
    param($WindowHours, $Repeat)
    $end = [datetime]'2026-01-02T00:00:00Z'
    $worker = [pscustomobject]@{NodeName='worker'; Status='Online'; ConcurrentJobsRunning=1; ConcurrentJobsLimit=8}
    # Build response data outside the timed section. Use a varying CPU signal.
    $benchData = @{}
    foreach ($signal in 'IntegrationRuntimeAvailableNodeNumber', 'IntegrationRuntimeAvailableMemory', 'Load') {
        $benchData[$signal] = foreach ($i in 1..(60 * $WindowHours)) {
            $value = switch ($signal) {
                IntegrationRuntimeAvailableNodeNumber { 1 }
                IntegrationRuntimeAvailableMemory { 4GB + ($i % 10) * 1MB }
                Load { 1 + $i % 5 }
            }
            [pscustomobject]@{TimeStamp=$end.AddMinutes(-$i); Average=$value; Total=1024}
        }
    }
    $benchData['Available Memory Bytes'] = $benchData.IntegrationRuntimeAvailableMemory
    function Invoke-SHIRRead($Command, $Arguments) {
        $reads[$Command]++
        switch ($Command) {
            Get-AzDataFactoryV2IntegrationRuntime { @{Nodes=@($worker)} }
            Get-AzDataFactoryV2IntegrationRuntimeMetric { @{Nodes=@($worker)} }
            Get-AzVM { @{Statuses=@([pscustomobject]@{Code='PowerState/running'})} }
            Get-AzMetric {
                foreach ($name in $Arguments.MetricName) {
                    [pscustomobject]@{Name=$name; Data=($benchData[$name] ?? $benchData.Load)}
                }
            }
            Get-AzDataFactoryV2PipelineRun { [pscustomobject]@{RunId='demo'; PipelineName='load'; Status='Succeeded'} }
            Get-AzDataFactoryV2ActivityRun {
                [pscustomobject]@{ActivityName='send'; ActivityType='Copy'; Status='Succeeded'
                    Output=@{effectiveIntegrationRuntime='ir'; dataWritten=1024; copyDuration=10}}
            }
            default { throw 'Unexpected synthetic read.' }
        }
    }
    $options = @{
        Context=@{Subscription=@{Id='synthetic'}}; EndUtc=$end; LookbackHours=$WindowHours
        VMName='host'; NodeVMMap=@{worker='host'}; IncludeCapacityAnalysis=$true; IncludePipeline=$true
    }
    $folder = [IO.Directory]::CreateTempSubdirectory('shir-bench-')
    try {
        for ($i = 0; $i -le $Repeat; $i++) {
            $reads = @{}
            $before = [GC]::GetTotalAllocatedBytes($true)
            $clock = [Diagnostics.Stopwatch]::StartNew()
            $report = Invoke-SHIRDailyReport rg factory ir @options
            $collection = $clock.ElapsedMilliseconds
            $clock.Restart()
            if (!(Test-SHIRGate $report -StrictTelemetry) -or !$report.Complete -or $report.Assessment.Health -ne 'Healthy' -or
                $report.Pipeline.SuccessfulCopies -ne 1 -or $report.NodeWorkload[0].VM.CPUSamples -ne 60 * $WindowHours) {
                throw 'Unexpected synthetic report.'
            }
            $gate = $clock.ElapsedMilliseconds
            $clock.Restart()
            foreach ($format in 'Html', 'Json', 'Markdown', 'Email') {
                Export-SHIRReport $report (Join-Path $folder.FullName "report.$format") $format
            }
            $export = $clock.ElapsedMilliseconds
            $allocated = [GC]::GetTotalAllocatedBytes($true) - $before
            if ($i -eq 0) { continue }
            [pscustomobject]@{
                Version = $report.ModuleVersion
                Hours = $WindowHours
                Iteration = $i
                CollectionMs = $collection
                GateMs = $gate
                ExportMs = $export
                AllocatedMiB = [math]::Round($allocated / 1MB, 1)
                ProcessPeakMiB = [math]::Round([Diagnostics.Process]::GetCurrentProcess().PeakWorkingSet64 / 1MB, 1)
                Reads = ($reads.Values | Measure-Object -Sum).Sum
                VMReads = $reads['Get-AzVM']
                MetricReads = $reads['Get-AzMetric']
            }
        }
    }
    finally { $folder.Delete($true) }
} $Hours $Iterations

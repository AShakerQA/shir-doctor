#Requires -Version 7.4
# Generate a synthetic report offline, without Azure modules or credentials.
param(
    [string]$Path = './showcase.html',
    [ValidateSet('Compact', 'Detailed')][string]$View = 'Compact',
    [ValidateSet('Html', 'Email')][string]$Format = 'Html',
    [ValidateSet('Plain', 'Branded')][string]$PrintStyle = 'Plain'
)

$ErrorActionPreference = 'Stop'
$module = Import-Module "$PSScriptRoot/../SHIRDoctor/SHIRDoctor.psd1" -Scope Local -PassThru
$report = & $module {
    $day = [datetime]::new(2026, 1, 15, 0, 0, 0, [DateTimeKind]::Utc)
    $runtimeName = 'demo-shir-west'
    $workers = foreach ($number in 1, 2) {
        [pscustomobject]@{
            NodeName = "worker-0$number"; Status = 'Online'; Version = '5.0.0.0'
            ConcurrentJobsRunning = 0; ConcurrentJobsLimit = 8
        }
    }
    $batches = @{}
    foreach ($hour in 2, 8, 14, 20) {
        $start = $day.AddHours($hour)
        $id = "batch-$hour"
        $batches[$id] = [pscustomobject]@{
            RunId = $id; RunGroupId = $id; IsLatest = $true
            PipelineName = 'Daily exports'; Status = 'Succeeded'
            RunStart = $start; RunEnd = $start.AddMinutes(4); LastUpdated = $start.AddMinutes(4)
        }
    }

    function Get-DemoActivity($Batch) {
        $bytes = (500 + 100 * $Batch.RunStart.Hour) * 1000000L
        foreach ($stage in 'Send', 'Retain') {
            $offset = if ($stage -eq 'Send') { 5 } else { 155 }
            $start = $Batch.RunStart.AddSeconds($offset)
            $seconds = if ($stage -eq 'Send') { 140 } else { 80 }
            [pscustomobject]@{
                ActivityName = $stage; ActivityType = 'Copy'; Status = 'Succeeded'; RetryAttempt = 0
                ActivityRunStart = $start; ActivityRunEnd = $start.AddSeconds($seconds)
                Output = @{
                    effectiveIntegrationRuntime = $runtimeName
                    dataRead = $bytes; dataWritten = $bytes; filesRead = 1; filesWritten = 1
                    throughput = $bytes / (1024 * $seconds); copyDuration = $seconds
                    durationInQueue = @{ integrationRuntimeQueue = 2 }
                }
            }
        }
    }

    function Get-DemoMetric($Metric) {
        $hourlyCPU = 12, 10, 35, 22, 14, 16, 20, 32, 59, 39, 28, 40, 31, 48, 74, 54, 39, 27, 31, 24, 48, 27, 20, 14
        $samples = foreach ($minute in 0..1439) {
            $time = $day.AddMinutes($minute)
            $cpu = $hourlyCPU[$time.Hour] + $minute % 7
            if ($time.Hour -eq 14 -and $time.Minute -lt 6) { $cpu = 89 }
            $queue = [math]::Max(0, $cpu - 47) / 8
            $value = switch ($Metric) {
                'IntegrationRuntimeCpuPercentage'         { $cpu }
                'IntegrationRuntimeAvailableMemory'       { 12GB - $cpu * 80MB }
                'IntegrationRuntimeAvailableNodeNumber'   { 2 }
                'IntegrationRuntimeQueueLength'           { $queue }
                'IntegrationRuntimeAverageTaskPickupDelay' { $queue * 0.4 }
                'Percentage CPU'                          { $cpu * 0.9 }
                'Available Memory Bytes'                  { 13GB - $cpu * 75MB }
                'Disk Read Bytes'                         { $cpu * 256KB }
                'Disk Write Bytes'                        { $cpu * 320KB }
                'Network In Total'                        { $cpu * 512KB }
                'Network Out Total'                       { $cpu * 480KB }
                default { throw 'Unexpected demo metric.' }
            }
            [pscustomobject]@{TimeStamp = $time; Average = $value; Total = $value}
        }
        [pscustomobject]@{Name = $Metric; Data = $samples}
    }

    # This replacement lives only in the child scope of the bundled module.
    function Invoke-SHIRRead($Command, $Arguments) {
        switch ($Command) {
            Get-AzDataFactoryV2IntegrationRuntime { @{Nodes = $workers} }
            Get-AzDataFactoryV2IntegrationRuntimeMetric { @{Nodes = $workers} }
            Get-AzVM { @{Statuses = @([pscustomobject]@{Code = 'PowerState/running'})} }
            Get-AzMetric { foreach ($metric in $Arguments.MetricName) { Get-DemoMetric $metric } }
            Get-AzDataFactoryV2PipelineRun { $batches.Values }
            Get-AzDataFactoryV2ActivityRun { Get-DemoActivity $batches[$Arguments.PipelineRunId] }
            default { throw 'Unexpected demo read.' }
        }
    }

    $options = @{
        Context = @{Subscription = @{Id = 'synthetic'}}
        EndUtc = $day.AddDays(1)
        VMName = 'worker-01'
        IncludePipeline = $true
        IncludeCapacityAnalysis = $true
        ActivityRoles = @{Send = 'Delivery'; Retain = 'Archive'}
        Objectives = @{NodeAvailability = 99.9; FactorySuccess = 99; DeliverySuccess = 99}
    }
    Invoke-SHIRDailyReport demo-group demo-factory $runtimeName @options
}
if (!$report.Complete -or $report.Pipeline.SuccessfulCopies -ne 8) { throw 'Incomplete demo report.' }
Export-SHIRReport -Report $report -Path $Path -Format $Format -View $View -PrintStyle $PrintStyle

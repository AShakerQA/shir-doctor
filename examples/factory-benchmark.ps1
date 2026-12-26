# Run in a fresh process with pwsh -NoProfile -File ./examples/factory-benchmark.ps1 -Runs 1000
param([ValidateRange(1,5000)][int]$Runs=1000)
$ErrorActionPreference='Stop'
Import-Module "$PSScriptRoot/../SHIRDoctor/SHIRDoctor.psd1" -Force
$module=Get-Module SHIRDoctor
$folder=New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) (New-Guid).ToString())
try {
    $clock=[diagnostics.stopwatch]::StartNew()
    $p=& $module {
        param($Count)
        function Invoke-SHIRRead($Command,$Arguments) {
            switch ($Command) {
                Get-AzDataFactoryV2PipelineRun {
                    foreach ($n in 1..$Count) {
                        [pscustomobject]@{RunId="run-$n";PipelineName='example';Status='Succeeded'}
                    }
                }
                Get-AzDataFactoryV2ActivityRun {
                    foreach ($name in 'send','archive') {
                        [pscustomobject]@{ActivityName=$name;ActivityType='Copy';Status='Succeeded'
                            Output=@{effectiveIntegrationRuntime='ir';dataWritten=100;copyDuration=10;filesWritten=1}}
                    }
                }
                default { throw 'Unexpected read' }
            }
        }
        Get-SHIRPipelinePerformance rg factory ir -MaxRuns $Count -Context @{} -ActivityRoles @{send='Delivery';archive='Archive'}
    } $Runs
    if ($p.SuccessfulCopies -ne 2*$Runs -or $p.Journeys.Count -ne $Runs) { throw 'Incorrect synthetic report' }
    $collect=$clock.ElapsedMilliseconds
    $clock.Restart()
    $report=@{Runtime='ir';EndUtc=[datetime]::UtcNow;Hours=24;Assessment=@{Health='Unknown'};Pipeline=$p}
    foreach ($format in 'Html','Json') { Export-SHIRReport $report "$folder/report.$format" $format }
    [pscustomobject]@{Runs=$Runs;Copies=$p.SuccessfulCopies;CollectionMs=$collect;ExportMs=$clock.ElapsedMilliseconds
        Bytes=(Get-ChildItem $folder.FullName | Measure-Object Length -Sum).Sum
        ProcessPeakMiB=[math]::Round([diagnostics.process]::GetCurrentProcess().PeakWorkingSet64/1MB,1)}
} finally { Remove-Item -LiteralPath $folder.FullName -Recurse -Force }

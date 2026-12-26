Describe 'Invoke-SHIRFleetReport' {
    It 'passes a target-specific VM CPU threshold to the health report' {
        $target = @{Environment='Test';Context=@{Subscription=@{Id='sub'}};SubscriptionId='sub';ResourceGroupName='rg';DataFactoryName='factory';IntegrationRuntimeName='ir';VMCPUWarning=92}
        Mock Invoke-SHIRHealthReport -ModuleName SHIRDoctor { @{Assessment=@{Health='Healthy'}} }
        (Invoke-SHIRFleetReport $target).Health | Should -Be Healthy
        Should -Invoke Invoke-SHIRHealthReport -ModuleName SHIRDoctor -ParameterFilter { $VMCPUWarning -eq 92 } -Times 1 -Exactly
    }
    It 'fails before collection for mismatched targets and isolates failed reads' {
        $t = @{Environment='Prod';Context=@{Subscription=@{Id='sub'}};SubscriptionId='sub';ResourceGroupName='rg';DataFactoryName='factory';IntegrationRuntimeName='ir'}
        Mock Invoke-SHIRHealthReport -ModuleName SHIRDoctor { throw 'private' }
        (Invoke-SHIRFleetReport $t).Health | Should -Be Unknown
        $t.SubscriptionId='wrong'
        { Invoke-SHIRFleetReport $t } | Should -Throw '*mismatch*'
        { Invoke-SHIRFleetReport @{} } | Should -Throw '*Missing*'
        Should -Invoke Invoke-SHIRHealthReport -ModuleName SHIRDoctor -Times 1 -Exactly
    }

    It 'isolates contexts and failures in parallel with the same results as serial collection' {
        # Workers import the module afresh. Scope the offline commands to that copy in every runspace.
        $copy = Join-Path $TestDrive 'SHIRDoctor'
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot '../SHIRDoctor') -Destination $copy -Recurse
        @'

function Get-AzDataFactoryV2IntegrationRuntime($DefaultProfile) {
    if ($DefaultProfile.Denied) { throw 'private-canary' }
    $node = [pscustomobject]@{
        NodeName = $DefaultProfile.Subscription.Id
        Status = 'Online'
        Version = [runspace]::DefaultRunspace.Id
    }
    @{Nodes = @($node)}
}
function Get-AzDataFactoryV2IntegrationRuntimeMetric($DefaultProfile) {
    @{Nodes = @([pscustomobject]@{
        NodeName = $DefaultProfile.Subscription.Id
        ConcurrentJobsRunning = 0
        ConcurrentJobsLimit = 4
    })}
}
function Get-AzMetric($DefaultProfile, $MetricName, $StartTime) {
    $value = if ($MetricName -eq 'IntegrationRuntimeQueueLength') { $DefaultProfile.Queue } else { 1 }
    @{Data = @(foreach ($i in 0..59) {
        [pscustomobject]@{TimeStamp = $StartTime.AddMinutes($i); Average = $value}
    })}
}
'@ | Add-Content -LiteralPath "$copy/SHIRDoctor.psm1"
        @'
$ErrorActionPreference = 'Stop'
$env:PSModulePath = "$PSHOME/Modules"
Import-Module "$PSScriptRoot/SHIRDoctor/SHIRDoctor.psd1"
$targets = foreach ($n in 3, 1, 4, 2) {
    @{
        Environment = "env-$n"
        SubscriptionId = "sub-$n"
        Context = @{
            Subscription = @{Id = "sub-$n"}
            Queue = if ($n -eq 2) { 10 } else { $n }
            Denied = $n -eq 3
        }
        ResourceGroupName = 'rg'
        DataFactoryName = 'factory'
        IntegrationRuntimeName = "ir-$n"
        VMCPUWarning = if ($n -eq 4) { 101 } else { 85 } # Fail binding in one worker.
    }
}
foreach ($limit in 1, 2) {
    foreach ($row in Invoke-SHIRFleetReport $targets -LookbackHours 1 -ThrottleLimit $limit) {
        $node = $row.Report.Nodes | Select-Object -First 1
        if ($node -and (($node.Version -eq [runspace]::DefaultRunspace.Id) -ne ($limit -eq 1))) {
            throw 'Unexpected collection runspace.'
        }
        $codes = $row.Report.CollectionErrors.Code -join ','
        $row.Environment, $row.Health, $row.Report.Runtime, $node.Name, $row.PeakQueue, $codes -join '/'
    }
}
# Leave the parent loaded but make the temporary manifest unavailable to new workers.
Rename-Item -LiteralPath "$PSScriptRoot/SHIRDoctor/SHIRDoctor.psd1" -NewName 'unavailable.psd1'
foreach ($row in Invoke-SHIRFleetReport $targets -ThrottleLimit 2) {
    $row.Environment, $row.Health, ($null -eq $row.Report), ($null -eq $row.PeakQueue) -join '/'
}
'@ | Set-Content "$TestDrive/fleet.ps1"
        $results = & pwsh -NoProfile -NonInteractive -File "$TestDrive/fleet.ps1" 2>&1
        $LASTEXITCODE | Should -Be 0 -Because "$results"
        $expected = @(
            'env-1/Healthy/ir-1/sub-1/1/'
            'env-2/Warning/ir-2/sub-2/10/'
            'env-3/Unknown/ir-3//3/CollectionFailed'
            'env-4/Unknown////'
        )
        $unavailable = @(foreach ($n in 1..4) { "env-$n/Unknown/True/True" })
        $results | Should -Be ($expected + $expected + $unavailable)
    }
}

Import-Module "$PSScriptRoot/../SHIRDoctor/SHIRDoctor.psd1" -Force
Describe 'Azure boundary' {
    InModuleScope SHIRDoctor {
        It 'rejects writes and absent subscriptions' {
            { Invoke-SHIRRead Remove-AzVM @{} $null } | Should -Throw
            { Invoke-SHIRRead Get-AzVM @{} $null } | Should -Throw
        }
        It 'sanitizes failures and returns successful reads' {
            function Get-AzVM { param($DefaultProfile) throw 'private error' }
            $ctx = @{Subscription=@{Id='sub'}}
            { Invoke-SHIRRead Get-AzVM @{} $ctx } | Should -Throw '*Azure read failed*'
            function Get-AzVM { param($DefaultProfile) $DefaultProfile.Subscription.Id }
            Invoke-SHIRRead Get-AzVM @{} $ctx | Should -Be sub
        }
        BeforeEach { $ctx = @{Subscription=@{Id='sub'}} }
        It 'does not count missing samples as zero' {
            Mock Invoke-SHIRRead { throw 'private' }
            $r = Invoke-SHIRHealthReport rg adf ir1 -VMName vm -Context $ctx
            $r.Assessment.Health | Should -Be Unknown
            $r.Assessment.Summary[0].Max | Should -BeNullOrEmpty
            $r.Assessment.Missing | Should -Contain VM
        }
        It 'distinguishes empty jobs from a failed snapshot' {
            Mock Invoke-SHIRRead {
                if ($Command -like '*Metric') { throw 'no job data' }
                @{Nodes=@(@{NodeName='one';Status='Online'})}
            }
            (Get-SHIRNode rg adf ir1 $ctx).Jobs | Should -BeNullOrEmpty
        }
        It 'joins only self-hosted resources and renders both formats' {
            Mock Invoke-SHIRRead {
                switch ($Command) {
                    Get-AzDataFactoryV2 { @{DataFactoryName='adf'} }
                    Get-AzDataFactoryV2IntegrationRuntime {
                        if ($Arguments.Status) { @{Nodes=@(@{NodeName='one';Status='Online';Version='5'})} }
                        else { @{Type='SelfHosted';Name='ir1'}; @{Type='Managed';Name='other'} }
                    }
                    Get-AzDataFactoryV2IntegrationRuntimeMetric { @{Nodes=@(@{NodeName='one';ConcurrentJobsRunning=0;ConcurrentJobsLimit=3})} }
                    Get-AzVM { [pscustomobject]@{Statuses=@([pscustomobject]@{Code='PowerState/running'})} }
                    Get-AzMetric {
                        $value = if ($Arguments.MetricName -like '*QueueLength') {0} else {1}
                        @{Data=@([pscustomobject]@{Average=$value;TimeStamp=[datetime]::UtcNow})*60}
                    }
                }
            }
            @(Get-SHIRInventory rg $ctx).Count | Should -Be 1
            $r = Invoke-SHIRHealthReport rg adf ir1 -Context $ctx -LookbackHours 1 -VMName vm
            $r.Assessment.Health | Should -Be Healthy
            $r.Nodes[0].Jobs | Should -Be 0
            $r.VM.PeakCPU | Should -Be 1
            $r.Assessment.Summary[3].Max | Should -Be 0
            Export-SHIRReport $r "$TestDrive/data.json"
            (Get-Content "$TestDrive/data.json" -Raw | ConvertFrom-Json).Runtime | Should -Be ir1
            Export-SHIRReport $r "$TestDrive/data.md" Markdown
            Get-Content "$TestDrive/data.md" -Raw | Should -Match 'QueueLength'
        }
    }
}
Describe 'Severity precedence' {
    It 'keeps known incidents visible during gaps' {
        $r = Test-SHIRHealth -Nodes @(@{Status='Offline'}) -Metrics @([pscustomobject]@{Name='CpuPercentage';Points=@(@{Average=90})})
        $r.Health | Should -Be Critical
        $r.Warnings | Should -Contain 'CPU threshold reached'
        $r.Missing | Should -Contain 'QueueLength'
    }
    It 'warns on queue threshold equality' {
        (Test-SHIRHealth -Metrics @([pscustomobject]@{Name='QueueLength';Points=@(@{Average=10})})).Health | Should -Be Warning
    }
}

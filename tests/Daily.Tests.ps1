Describe 'Daily report' {
    BeforeEach {
        $params=@{ResourceGroupName='rg';DataFactoryName='adf';IntegrationRuntimeName='ir';Context=@{Subscription=@{Id=[guid]::NewGuid()}}}
        $params.LookbackHours = 1
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -eq 'Get-AzVM') { return @{Statuses = @(@{Code = 'PowerState/running'})} }
            if ($Command -in 'Get-AzVMExtension', 'Get-AzDataFactoryV2PipelineRun') { return }
            if ($Command -eq 'Invoke-AzOperationalInsightsQuery') {
                return @{Results = @(
                    @{Signal='Memory'; Samples=60; MinimumMB=512; Latest='2026-01-01T23:59:00Z'}
                    @{Signal='Disk'; Volume='C:'; Samples=60; MinimumMB=4096; Latest='2026-01-01T23:59:00Z'}
                )}
            }
            if ($Command -eq 'Get-AzMetric') {
                foreach ($metric in $Arguments.MetricName) {
                    [pscustomobject]@{Name = $metric; Data = @(foreach ($minute in 1..60) {
                        [pscustomobject]@{TimeStamp = $Arguments.EndTime.AddMinutes(-$minute); Average = 1; Total = 0}
                    })}
                }
                return
            }
            @{Nodes = @([pscustomobject]@{NodeName='node'; Status='Online'; ConcurrentJobsRunning=0; ConcurrentJobsLimit=3})}
        }
    }
    It 'matches end times and preserves module metadata' {
        $params.EndUtc = [datetime]'2026-01-02T00:00:20Z'
        $r=Invoke-SHIRDailyReport @params -VMName vm -IncludeGuestMetrics -WorkspaceId ([guid]::NewGuid()) -IncludePipeline
        $r.Guest.EndUtc | Should -Be $r.Pipeline.WindowEnd
        $r.EndUtc.Second | Should -Be 0
        $r.ModuleVersion | Should -Be (Get-Module SHIRDoctor).Version.ToString()
        $r.Complete | Should -BeTrue
        Test-SHIRGate $r | Should -BeTrue
        Test-SHIRGate ($r | ConvertTo-Json -Depth 16 | ConvertFrom-Json) | Should -BeTrue
        $r.Guest.Counters[0].Sufficient = $false
        Test-SHIRGate $r -AllowPartial | Should -BeFalse
        $r.Guest.Counters[0].Sufficient = $true
        $r.Guest.QueryErrors.Perf = 'Unknown'
        Test-SHIRGate $r -AllowPartial | Should -BeFalse
    }
    It 'rejects impossible VM observations and a known outage even when other data is partial' {
        $r = Invoke-SHIRDailyReport @params -VMName vm
        Test-SHIRGate $r | Should -BeTrue
        $r.VM.PeakCPU = 101
        Test-SHIRGate $r | Should -BeFalse
        $r.VM.PeakCPU = 1
        $r.VM.CPUSamples = 61
        Test-SHIRGate $r | Should -BeFalse
        $r.VM.CPUSamples = 60
        $r.VM.IO.'Network In Total'.Samples = 61
        Test-SHIRGate $r | Should -BeFalse
        $r.VM.IO.'Network In Total'.Samples = 60
        $r.Complete = $false
        $r.Gaps = @('Missing evidence')
        Test-SHIRGate $r -AllowPartial | Should -BeTrue
        $r.VM.Power = 'PowerState/deallocated'
        Test-SHIRGate $r -AllowPartial | Should -BeFalse
    }
    It 'keeps health when unrelated sources fail' {
        Mock Get-SHIRPipelinePerformance -ModuleName SHIRDoctor { throw 'secret' }
        Mock Get-SHIRGuestHealth -ModuleName SHIRDoctor { throw 'private' }
        $r=Invoke-SHIRDailyReport @params -VMName vm -IncludeGuestMetrics -WorkspaceId ([guid]::NewGuid()) -IncludePipeline
        $r.Gaps.Count | Should -Be 2
        $r.Assessment.Health | Should -Be Healthy
        Test-SHIRGate $r | Should -BeFalse
        Test-SHIRGate $r -AllowPartial | Should -BeTrue
    }
    It 'flags sparse evidence without failing unrequested signals' {
        Mock Get-SHIRPipelinePerformance -ModuleName SHIRDoctor { @{Incomplete=$true} }
        Mock Get-SHIRGuestHealth -ModuleName SHIRDoctor { @{Counters=@()} }
        (Invoke-SHIRDailyReport @params).Complete | Should -BeTrue
        (Invoke-SHIRDailyReport @params -IncludePipeline -IncludeGuestMetrics -VMName vm -WorkspaceId ([guid]::NewGuid())).Gaps.Count | Should -Be 3
        {Invoke-SHIRDailyReport @params -IncludeVM} | Should -Throw
        {Invoke-SHIRDailyReport @params -VMName vm -IncludeGuestMetrics} | Should -Throw
    }
}

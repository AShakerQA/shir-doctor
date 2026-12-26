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
        $r.VM.CollectionErrors = @(@{Metric='Percentage CPU'; Code='InvalidSamples'})
        Test-SHIRGate $r | Should -BeFalse
        $r.VM.CollectionErrors[0].Metric = 'Available Memory Bytes'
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
        $r.VM.CPUSamples = 61
        Test-SHIRGate $r -AllowPartial | Should -BeFalse
        $r.VM.CPUSamples = 60
        $r.VM.IO.'Network In Total'.Samples = 61
        Test-SHIRGate $r -AllowPartial | Should -BeFalse
        $r.VM.IO.'Network In Total'.Samples = 60
        $r.VM.Power = 'PowerState/deallocated'
        Test-SHIRGate $r -AllowPartial | Should -BeFalse
    }
    It 'distinguishes a missing VM power snapshot from a stopped VM' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor { @{Statuses = @()} } -ParameterFilter { $Command -eq 'Get-AzVM' }
        $r = Invoke-SHIRDailyReport @params -VMName vm -QueueWarning 1
        $r.Assessment.Health | Should -Be Warning
        $r.Gaps | Should -Contain 'VM'
        Test-SHIRGate $r | Should -BeFalse
        Test-SHIRGate $r -AllowPartial | Should -BeTrue
        $r.VM.Power = 'PowerState/stopped'
        Test-SHIRGate $r -AllowPartial | Should -BeFalse
        $r.VM = @{}
        Test-SHIRGate $r -AllowPartial | Should -BeFalse
    }
    It 'checks guest floors even without a policy and retains genuine warning decisions' {
        $params.EndUtc = [datetime]'2026-01-02T00:00:00Z'
        $params.VMName = 'vm'
        $params.IncludeGuestMetrics = $true
        $params.WorkspaceId = [guid]::NewGuid()
        $params.GuestVolumes = @('C:')
        $params.GuestDiskFloorMB = 4096
        $r = Invoke-SHIRDailyReport @params -GuestMemoryFloorMB 512
        Test-SHIRGate $r -FailOn Warning | Should -BeTrue
        $json = $r | ConvertTo-Json -Depth 16
        foreach ($change in @(
            { $r.Guest.Counters[0].MinimumMB = 511 }
            { $r.Guest.Counters[1].MinimumMB = 4095 }
            { $r.ComparisonProfile = $r.ComparisonProfile.Replace('C:', 'D:') }
        )) {
            $r = $json | ConvertFrom-Json -AsHashtable
            & $change
            Test-SHIRGate $r -FailOn Warning | Should -BeFalse -Because "$change contradicts a healthy assessment"
        }
        $r = Invoke-SHIRDailyReport @params -GuestMemoryFloorMB 513
        $r.Assessment.Health | Should -Be Warning
        Test-SHIRGate $r | Should -BeTrue
        Test-SHIRGate $r -FailOn Warning | Should -BeFalse
    }
    It 'replays host policies against the selected volumes and measurements across JSON round trips' {
        $params.EndUtc = [datetime]'2026-01-02T00:00:20Z'
        $policy = @{thresholds=@{minimumOnlineNodes=1; minimumMemoryMB=512; minimumDiskFreeGB=4; cpuWarningPercent=85}}
        $r = Invoke-SHIRDailyReport @params -VMName vm -IncludeGuestMetrics -WorkspaceId ([guid]::NewGuid()) -GuestVolumes C: -Policy $policy
        Test-SHIRGate $r | Should -BeTrue
        $json = $r | ConvertTo-Json -Depth 16
        Test-SHIRGate ($json | ConvertFrom-Json) | Should -BeTrue
        foreach ($change in @(
            { $r.Guest.Counters[0].MinimumMB = 256 }
            { $r.Guest.Counters[1].MinimumMB = 1024 }
            { $r.VM.PeakCPU = 30 }
            { $r.ComparisonProfile = 'invalid' }
            { $r.ComparisonProfile = $r.ComparisonProfile.Replace('C:', 'D:') }
        )) {
            $r = $json | ConvertFrom-Json -AsHashtable
            Test-SHIRGate $r | Should -BeTrue
            & $change
            Test-SHIRGate $r -AllowPartial | Should -BeFalse -Because "$change must invalidate the policy result"
        }
    }
    It 'reconciles guest coverage with the query window, source and measurements' {
        $params.EndUtc = [datetime]'2026-01-02T00:00:00Z'
        $r = Invoke-SHIRDailyReport @params -VMName vm -IncludeGuestMetrics -WorkspaceId ([guid]::NewGuid())
        $json = ConvertTo-Json -InputObject $r -Depth 16
        Test-SHIRGate (ConvertFrom-Json -InputObject $json -AsHashtable) | Should -BeTrue
        foreach ($change in @(
            { $guest.StartUtc = $guest.EndUtc }
            { $guest.Counters = @() }
            { $guest.Sources.Perf = 'NoData' }
            { $guest.Sources.InsightsMetrics = 'QueryFailed' }
            { $guest.Counters[1].Volume = ' ' }
            { $row.Source = 'unknown' }
            { $row.Signal = 'unknown' }
            { $row.Remove('MinimumMB') }
            { $row.MinimumMB = -1 }
            { $row.Samples = 0 }
            { $row.Samples = 56 }
            { $row.Samples = 61 }
            { $row.Latest = $null }
            { $row.Latest = 'invalid' }
            { $row.Latest = $guest.StartUtc }
            { $row.Latest = $guest.EndUtc }
        )) {
            $r = ConvertFrom-Json -InputObject $json -AsHashtable
            $guest = $r.Guest
            $row = $guest.Counters[0]
            & $change
            Test-SHIRGate $r -AllowPartial | Should -BeFalse -Because "$change contradicts the guest evidence"
        }
    }
    It 'allows an empty fallback source and distinguishes sparse guest data from invalid readings' {
        $params.EndUtc = [datetime]'2026-01-02T00:00:00Z'
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor { @{Results = @()} } -ParameterFilter {
            $Command -eq 'Invoke-AzOperationalInsightsQuery' -and $Arguments.Query -like 'InsightsMetrics*'
        }
        $r = Invoke-SHIRDailyReport @params -VMName vm -IncludeGuestMetrics -WorkspaceId ([guid]::NewGuid())
        $r.Guest.Sources.InsightsMetrics | Should -Be NoData
        Test-SHIRGate $r | Should -BeTrue
        $r.Guest.Sources.InsightsMetrics = 'QueryFailed'
        $r.Guest.QueryErrors.InsightsMetrics = 'Unknown'
        $r.Complete = $false
        $r.Gaps = @('Guest query incomplete', 'Guest Memory')
        $row = $r.Guest.Counters[0]
        $row.Samples = 1
        $row.Latest = $null
        $row.Sufficient = $false
        Test-SHIRGate $r | Should -BeFalse
        Test-SHIRGate $r -AllowPartial | Should -BeTrue
        Test-SHIRGate ($r | ConvertTo-Json -Depth 16 | ConvertFrom-Json) -AllowPartial | Should -BeTrue
        $row.Samples = 0
        Test-SHIRGate $r -AllowPartial | Should -BeFalse
        $r.Guest.Counters = @()
        $r.Guest.Sources.Perf = 'NoData'
        $r.Gaps += 'Guest Disk'
        Test-SHIRGate $r -AllowPartial | Should -BeTrue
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

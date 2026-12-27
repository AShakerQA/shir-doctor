Describe 'Environment policies' {
    It 'uses inclusive limits and gates on a breach independently of health' {
        $policy=Get-Content "$PSScriptRoot/../examples/policy.json" -Raw | ConvertFrom-Json -AsHashtable
        $r=@{Hours=24;Assessment=@{Health='Healthy'}
            VM=@{PeakCPU=80;CPUSamples=1440}
            Nodes=@([pscustomobject]@{Name='a';Status='Online'},[pscustomobject]@{Name='b';Status='Online'})
            Pipeline=@{FactorySucceeded=19;FactoryFailures=1;Copies=@([pscustomobject]@{QueueSeconds=30})}
            Guest=@{Counters=@([pscustomobject]@{Signal='Memory';MinimumMB=2048;Sufficient=$true},
                [pscustomobject]@{Signal='Disk';MinimumMB=20480;Volume='C:';Sufficient=$true})}}
        $r.PolicyResults=@(Test-SHIRPolicy $r $policy -GuestVolumes C:)
        @($r.PolicyResults | Where-Object State -EQ Pass).Count | Should -Be 6
        Test-SHIRGate $r | Should -BeTrue
        $r.Pipeline.FactoryFailures=2
        $r.VM.PeakCPU=81
        $r.Nodes=$r.Nodes[0]
        $r.PolicyResults=@(Test-SHIRPolicy $r $policy -GuestVolumes C:,D:)
        @($r.PolicyResults | Where-Object State -EQ Breach).Count | Should -Be 3
        ($r.PolicyResults | Where-Object Rule -EQ minimumDiskFreeGB).State | Should -Be Unknown
        Test-SHIRGate $r | Should -BeFalse
    }
    It 'checks policy shape and preserves missing evidence' {
        { Test-SHIRPolicy @{} @{} } | Should -Throw '*thresholds*'
        { Test-SHIRPolicy @{} @{thresholds=@{cpuWarningPercent=101}} } | Should -Throw '*Invalid*'
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {throw 'offline'}
        $r=Invoke-SHIRDailyReport rg factory ir -Context @{Subscription=@{Id='sub'}} -Policy @{thresholds=@{minimumOnlineNodes=1}}
        $r.Gaps | Should -Contain 'Policy evidence'
        Export-SHIRReport $r "$TestDrive/policy.html" Html
        Get-Content "$TestDrive/policy.html" -Raw | Should -Match 'Monitoring policy'
    }
}

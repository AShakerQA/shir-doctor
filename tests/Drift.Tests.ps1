Describe 'Configuration evidence' {
    InModuleScope SHIRDoctor {
        It 'compares topology across profile changes but suppresses unreadable settings' {
            $old=@{Nodes=@(@{Name='worker';Version='1';Limit=4},@{Name='old'});VMName='vm'
                Audit=@(@{Check='VMSize';State='Observed';Detail='small'},@{Check='MonitorAgent';State='Observed';Detail=1})}
            $new=@{Nodes=@(@{Name='worker';Version='2';Limit=8},@{Name='new'});VMName='vm'
                Audit=@(@{Check='VMSize';State='Observed';Detail='large'},@{Check='MonitorAgent';State='Unknown'})}
            $rows=@(Get-SHIRDrift $new $old)
            $rows.Count | Should -Be 5
            $rows.Setting | Should -Contain 'Node/old/Registered'
            $new.Nodes=@()
            @(Get-SHIRDrift $new $old).Count | Should -Be 1
            Get-SHIRDrift $new $null | Should -BeNullOrEmpty
        }
    }
    It 'matches yesterday by target before filtering profiles' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor { throw 'offline' }
        $ctx=@{Subscription=@{Id='s'}}
        $end=[datetime]::UtcNow.Date
        $old=Invoke-SHIRDailyReport rg f ir -Context $ctx -VMName alpha -EndUtc $end.AddDays(-1)
        $r=Invoke-SHIRDailyReport rg f ir -Context $ctx -VMName beta -EndUtc $end -History @($old)
        $r.Drift.Changes[0].Setting | Should -Be MappedVM
        $r.Drift.HasPrevious | Should -BeTrue
        Export-SHIRReport $r "$TestDrive/drift.html" Html
        Get-Content "$TestDrive/drift.html" -Raw | Should -Match 'MappedVM'
    }
}

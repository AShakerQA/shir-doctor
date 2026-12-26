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

Describe 'Daily audit order' {
    It 'compares current monitoring evidence with the preceding UTC day' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor { throw 'offline' }
        Mock Get-SHIRAudit -ModuleName SHIRDoctor {
            [pscustomobject]@{Check = 'FactoryDiagnostics'; State = 'Observed'; Detail = 2}
        }
        $end = [datetime]::UtcNow.Date
        $prior = @{
            Target = 'sub/rg/factory'
            Runtime = 'ir'
            Hours = 24
            EndUtc = $end.AddDays(-1)
            Audit = @(@{Check = 'FactoryDiagnostics'; State = 'Observed'; Detail = 1})
        }
        $params = @{
            Context = @{Subscription = @{Id = 'sub'}}
            EndUtc = $end
            History = @($prior)
        }
        $report = Invoke-SHIRDailyReport rg factory ir @params -IncludeAudit
        $report.Drift.Changes.Setting | Should -Contain 'Audit/FactoryDiagnostics'
        $report.Drift.Changes[0].Previous | Should -Be 'Observed 1'
        $report.Drift.Changes[0].Current | Should -Be 'Observed 2'

        $withoutAudit = Invoke-SHIRDailyReport rg factory ir @params
        $withoutAudit.Drift.Changes | Should -BeNullOrEmpty
        Should -Invoke Get-SHIRAudit -ModuleName SHIRDoctor -Exactly -Times 1
    }
}

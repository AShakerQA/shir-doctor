Describe 'Minimum online workers with missing status' {
    BeforeAll {
        $policy = @{thresholds=@{minimumOnlineNodes=2}}
        $worker = @{Name='a'; Status='Online'}
        $unknown = @{Name='b'; Status=$null}
    }

    It 'uses an upper bound only to prove a shortfall' {
        $r = @{Nodes=@($worker, $unknown)}
        (Test-SHIRPolicy $r $policy).State | Should -Be Unknown
        $r.Nodes += @{Name='c'; Status='Online'}
        (Test-SHIRPolicy $r $policy).State | Should -Be Unknown
        $r.Nodes = @(@{Name='a'; Status='Offline'}, $unknown)
        $result = Test-SHIRPolicy $r $policy
        $result.State | Should -Be Breach
        $result.Observed | Should -BeNullOrEmpty
        $r.Nodes = @($worker, @{Name='b'; Status='online'})
        (Test-SHIRPolicy $r $policy).State | Should -Be Pass
    }

    It 'distinguishes unavailable or ambiguous inventory from a successful empty read' {
        foreach ($nodes in $null, @($unknown, @{Name='B'; Status='Offline'}), @(@{Status=$null})) {
            (Test-SHIRPolicy @{Nodes=$nodes} $policy).State | Should -Be Unknown
        }
        $r = @{Nodes=@(); CollectionErrors=@(@{Metric='Nodes';Code='AccessDenied'})}
        (Test-SHIRPolicy $r $policy).State | Should -Be Unknown
        $r.CollectionErrors = @()
        $result = Test-SHIRPolicy $r $policy
        $result.State | Should -Be Breach
        $result.Observed | Should -Be 0
    }

    It 'preserves an unavailable inventory through export and gate evaluation' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -ne 'Get-AzMetric') { throw 'inventory unavailable' }
            @{Data=@(foreach ($i in 0..59) {
                @{TimeStamp=$Arguments.StartTime.AddMinutes($i); Average=1+$i%2}
            })}
        }
        $r = Invoke-SHIRDailyReport rg f ir -Context @{Subscription=@{Id='s'}} -LookbackHours 1 -QueueWarning 1 -Policy $policy
        $r.Assessment.Health | Should -Be Warning
        $r.Complete | Should -BeFalse
        $r.Gaps | Should -Contain 'Nodes'
        $r.PolicyResults[0].State | Should -Be Unknown
        Test-SHIRGate $r | Should -BeFalse
        Test-SHIRGate $r -AllowPartial | Should -BeTrue
        Test-SHIRGate $r -AllowPartial -FailOn Warning | Should -BeFalse
        Test-SHIRGate $r -AllowPartial -StrictTelemetry | Should -BeFalse
        Export-SHIRReport $r "$TestDrive/unavailable.json" Json
        $saved = Get-Content "$TestDrive/unavailable.json" -Raw | ConvertFrom-Json
        $saved.PolicyResults[0].State | Should -Be Unknown
        $saved.Complete | Should -BeFalse
        Test-SHIRGate $saved | Should -BeFalse
        Test-SHIRGate $saved -AllowPartial | Should -BeTrue
    }

    It 'keeps an impossible two-worker minimum blocking through partial collection and export' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -eq 'Get-AzMetric') {
                return @{Data=@(foreach ($i in 0..59) {
                    @{TimeStamp=$Arguments.StartTime.AddMinutes($i); Average=1+$i%2}
                })}
            }
            @{Nodes=@(@{NodeName='a';Status=$null;ConcurrentJobsRunning=0;ConcurrentJobsLimit=3})}
        }
        $r = Invoke-SHIRDailyReport rg f ir -Context @{Subscription=@{Id='s'}} -LookbackHours 1 -QueueWarning 1 -Policy $policy
        $r.Assessment.Health | Should -Be Warning
        $r.Gaps | Should -Contain 'Node status'
        $r.PolicyResults[0].State | Should -Be Breach
        $r.PolicyResults[0].Observed | Should -BeNullOrEmpty
        Test-SHIRGate $r -AllowPartial | Should -BeFalse
        foreach ($format in 'Json','Markdown','Html','Email') {
            $path = "$TestDrive/nodes.$($format.ToLowerInvariant())"
            Export-SHIRReport $r $path $format
            (Get-Item $path).Length | Should -BeGreaterThan 0
        }
        $saved = Get-Content "$TestDrive/nodes.json" -Raw | ConvertFrom-Json
        Test-SHIRGate $saved -AllowPartial | Should -BeFalse
        $saved.PolicyResults[0].State = 'Unknown'
        $saved.Gaps += 'Policy evidence'
        Test-SHIRGate $saved -AllowPartial | Should -BeFalse
        $saved.PolicyResults[0].Limit = 1
        $saved.PolicyThresholds.minimumOnlineNodes = 1
        Test-SHIRGate $saved -AllowPartial | Should -BeTrue
    }
}

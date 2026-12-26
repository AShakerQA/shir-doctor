Describe 'Chronology' {
    InModuleScope SHIRDoctor {
        It 'bounds times, limits fields and leaves an open gap after a denied read' {
            $t=[datetime]::UtcNow.Date
            $r=@{Target='s/rg/f';VMName='worker';VMResourceGroup='g';StartUtc=$t;EndUtc=$t.AddDays(1)
                Availability=@{Periods=@(@{StartUtc=$t;EndUtc=$t.AddMinutes(2);Minutes=2})}
                Pipeline=@{ObservedRuns=@(@{Status='Failed';End=$t.AddDays(1)});Copies=@(@{Status='Failed';EndUtc=$t.AddSeconds(2)})}}
            Mock Invoke-SHIRRead {
                if ($Arguments.ResourceId -like '*Compute*') {throw 'hidden'}
                @{EventTimestamp=$Arguments.StartTime.AddSeconds(1);OperationName=@{Value='factory/write'};Caller='hidden'}
            }
            $result=Get-SHIRTimeline $r @{'Percentage CPU'=@{$t=88}} 85 @{} $true
            $result.Events.Event | Should -Be @('ZeroNodes','HighCPU','factory/write','Failed','ZeroObservationEnded')
            $result.Errors | Should -Contain 'VM/CollectionFailed'
            ($result | ConvertTo-Json -Depth 8) | Should -Not -Match hidden
        }
    }
    It 'preserves daily output if log access fails' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor { throw 'offline' }
        $r=Invoke-SHIRDailyReport rg f ir -IncludeActivityLog -Context @{Subscription=@{Id='s'}}
        $r.Gaps | Should -Contain 'Activity log'
    }
}

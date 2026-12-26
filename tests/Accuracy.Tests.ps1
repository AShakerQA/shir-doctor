Describe 'Report consistency' {
    It 'uses only successful durations and retains failed attempts' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -like '*PipelineRun') { @{RunId='a'} }
            else {
                foreach ($s in 'Succeeded','Failed') {
                    $t=if ($s -eq 'Succeeded') {2} else {999}
                    @{ActivityType='Copy';Status=$s;Output=@{effectiveIntegrationRuntime='ir';copyDuration=$t;durationInQueue=@{integrationRuntimeQueue=$t}}}
                }
            }
        }
        $p=Get-SHIRPipelinePerformance rg adf ir -Context @{}
        $p.P95CopySeconds | Should -Be 2
        $p.P95QueueSeconds | Should -Be 2
        $p.Copies.Count | Should -Be 2
    }
    It 'reports a new daily gap even when health stays the same' {
        Mock Invoke-RestMethod -ModuleName SHIRDoctor {}
        $r=@{EndUtc=[datetime]::UtcNow;Gaps=@();Assessment=@{Health='Healthy';Missing=@()}}
        $url=ConvertTo-SecureString 'https://example.invalid/hook' -AsPlainText -Force
        Send-SHIRDigest $r $url example.invalid "$TestDrive/state" | Should -Be Sent
        $r.Gaps=@('Guest Memory')
        Send-SHIRDigest $r $url example.invalid "$TestDrive/state" | Should -Be Sent
        Should -Invoke Invoke-RestMethod -ModuleName SHIRDoctor -Exactly -Times 1 -ParameterFilter { $Body -match 'Gaps 1' }
    }
    It 'reports safe node errors and human-readable units' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor { throw 'private' }
        $r=Invoke-SHIRHealthReport rg adf ir -VMName vm -Context @{Subscription=@{Id='sub'}}
        $r.CollectionErrors.Metric | Should -Contain Nodes
        $r.VM.AvailableMemory.MinBytes=9.25GB
        Export-SHIRReport $r "$TestDrive/a" Html
        Get-Content "$TestDrive/a" -Raw | Should -Match '9.25 GiB'
    }
}

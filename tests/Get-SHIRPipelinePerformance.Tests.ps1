Describe 'Get-SHIRPipelinePerformance' {
    It 'isolates runtimes, omits sensitive inputs and preserves zero values' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -like '*PipelineRun') { [pscustomobject]@{Status='Failed';RunId='a'} }
            else {
                foreach ($ir in 'ir1','ir2') {
                    @{ActivityType='Copy';Output=@{effectiveIntegrationRuntime=$ir;throughput=0;secret='sensitive'}}
                }
                @{ActivityType='Copy';Output=$null}
            }
        }
        $r = Get-SHIRPipelinePerformance rg adf ir1 -Context @{}
        $r.FactoryFailures | Should -Be 1
        $r.Incomplete | Should -BeTrue
        $r.Copies.Count | Should -Be 1
        $r.MeanKBps | Should -Be 0
        $r | ConvertTo-Json -Depth 5 | Should -Not -Match sensitive
    }
}

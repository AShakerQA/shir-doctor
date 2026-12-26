Describe 'Activity timing' {
    It 'unions concurrent and clipped activities and records missing timing' {
        $t=[datetime]::UtcNow
        $run=@{RunStart=$t;RunEnd=$t.AddSeconds(100)}
        $spans=foreach ($i in -10,0,50,90) { @{ActivityRunStart=$t.AddSeconds($i);ActivityRunEnd=$t.AddSeconds($i+20)} }
        $r=Get-SHIRPipelineBreakdown $run ($spans+@(@{}))
        $r.CoveredSeconds | Should -Be 50
        $r.UnobservedSeconds | Should -Be 50
        $r.Untimed | Should -Be 1
        (Get-SHIRPipelineBreakdown @{}).CoveredSeconds | Should -BeNullOrEmpty
    }
    It 'separates repeated bytes by explicit role' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -like '*PipelineRun') { @{PipelineName='p';RunId='abc'} }
            else {
                foreach ($name in 'send','save','misc') {
                    @{ActivityName=$name;ActivityType='Copy';Status='Succeeded';Output=@{effectiveIntegrationRuntime='ir';dataWritten=100}}
                }
            }
        }
        $r=Get-SHIRPipelinePerformance rg adf ir -Context @{} -ActivityRoles @{'p/send'='Delivery';send='Backup';save='Archive'}
        $r.Copies.Role -join ',' | Should -Be 'Delivery,Archive,Unclassified'
        $r.RoleTotals.Count | Should -Be 3
        $r.SuccessfulCopyBytes | Should -Be 300
        ($r.RoleTotals | Where-Object Role -eq Delivery).Bytes | Should -Be 100
        {Get-SHIRPipelinePerformance rg adf ir -Context @{} -ActivityRoles @{x='bogus'}} | Should -Throw
    }
}

Describe 'Definition mapping' {
    It 'walks nested references and drops expressions, connection details and query errors' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            switch ($Command) {
                Get-AzDataFactoryV2Pipeline { @{PipelineName='p';Activities=@(@{Name='loop';Activities=@(@{Name='send';Inputs=@(@{ReferenceName='d'});Pipeline=@{ReferenceName='@secret'}})})} }
                Get-AzDataFactoryV2Dataset { @{Name='d';Properties=@{LinkedServiceName=@{ReferenceName='store'}}} }
                Get-AzDataFactoryV2LinkedService { @{Name='store';Properties=@{ConnectVia=@{ReferenceName='ir'};Password='secret'}} }
                Get-AzDataFactoryV2Trigger { @{Name='t';Properties=@{Pipelines=@(@{PipelineReference=@{ReferenceName='p'}})}} }
                default { throw 'secret' }
            }
        }
        $r=Invoke-SHIRDailyReport rg f ir -Context @{Subscription=@{Id='s'}} -IncludeDependencies
        $r.Dependencies.Unresolved | Should -Be 1
        foreach ($to in 'Pipeline/p','Dataset/d','Runtime/ir','LinkedService/store') { $r.Dependencies.Edges.Target | Should -Contain $to }
        ($r | ConvertTo-Json -Depth 16) | Should -Not -Match secret
        Export-SHIRReport $r "$TestDrive/map.html" Html
        Get-Content "$TestDrive/map.html" -Raw | Should -Match 'Runtime/ir'
    }
    It 'keeps unavailable scopes separate' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {throw 'offline'}
        $r=Invoke-SHIRDailyReport rg f ir -Context @{Subscription=@{Id='s'}} -IncludeDependencies
        $r.Dependencies.Errors.Count | Should -Be 4
        $r.Gaps | Should -Contain 'Factory references'
    }
}

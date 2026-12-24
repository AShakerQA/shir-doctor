Describe 'Export-SHIREvidence' {
    It 'exports only sanitised aggregate evidence and splits the deployment minute' {
        $time=[datetimeoffset]::UtcNow
        $r=@{Runtime='private-example';EndUtc=$time.UtcDateTime;Hours=1;Nodes=@([pscustomobject]@{Name='private-node';Jobs=1;Limit=3})}
        $series=@{Name='QueueLength';Points=@(@{TimeStamp=$time.AddMinutes(-1);Average=0},@{TimeStamp=$time;Average=3})}
        $path="$TestDrive/bundle.json"
        Export-SHIREvidence $r @($series) $path -DeploymentUtc $time
        $json=Get-Content $path -Raw
        $json | Should -Not -Match 'private'
        $data=$json | ConvertFrom-Json
        $data.Windows[0].BeforeMean | Should -Be 0
        $data.Windows[0].AfterMean | Should -Be 3
        $data.KnownLimits | Should -Be 3
    }
}

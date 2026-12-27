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

Describe 'UTC arguments and metric buckets' {
    It 'keeps unzoned deployment boundaries aligned with equivalent offset instants' {
        $date = [datetime]::new(2026,7,1,0,30,0)
        $r = @{EndUtc=$date.AddMinutes(30);Hours=1}
        $series = @{Name='QueueLength';Points=@(
            @{TimeStamp=$date.AddMinutes(-1);Average=1}
            @{TimeStamp=$date;Average=3}
        )}
        $path = "$TestDrive/windows.json"
        Export-SHIREvidence $r @($series) $path -DeploymentUtc @($date,'2026-07-01T01:30+01:00')
        $data = Get-Content $path -Raw | ConvertFrom-Json
        $data.Windows.Count | Should -Be 2
        foreach ($window in $data.Windows) {
            $window.Deployment.ToString('o') | Should -Be '2026-07-01T00:30:00.0000000Z'
            $window.BeforeCount | Should -Be 1
            $window.AfterCount | Should -Be 1
        }
    }

    It 'accepts an ISO date as midnight for a history cutoff and rejects invalid dates' {
        $valid = "$TestDrive/shir-20260701-0000.json"
        Set-Content $valid 'invalid'
        foreach ($day in '2026-07-02', [datetime]::new(2026,7,2), '2026-07-01T20:00:00-04:00') {
            { Import-SHIRHistory $TestDrive -EndUtc $day } | Should -Throw '*malformed*'
        }
        { Import-SHIRHistory $TestDrive -EndUtc '2026-02-29' } | Should -Throw '*UTC*'
    }
}

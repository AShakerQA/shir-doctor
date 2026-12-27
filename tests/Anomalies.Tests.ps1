Describe 'Transfer medians' {
    InModuleScope SHIRDoctor {
        It 'skips an invalid historical measurement without losing other transfer signals' {
            $days = foreach ($age in 0..7) {
                $copy = @{Pipeline='p'; Activity='a'; Role='Delivery'; Status='Succeeded'; Bytes=100; Seconds=1.5}
                @{EndUtc=([datetime]'2026-07-01T00:00Z').AddDays(-$age); Pipeline=@{Copies=@($copy)}}
            }
            $days[0].Pipeline.Copies[0].Bytes = 50
            $days[0].Pipeline.Copies[0].Seconds = 3
            foreach ($bad in 'unavailable', '100', 100.5, $true) {
                $days[1].Pipeline.Copies[0].Bytes = $bad
                $rows = @(Get-SHIRTransferAnomaly $days[0] $days[1..7])
                $rows.Count | Should -Be 1
                $rows[0].Metric | Should -Be Seconds
            }
        }

        It 'weights days equally and skips incomplete days and role changes' {
            $days=foreach ($n in 0..7) {
                $copy=[pscustomobject]@{Pipeline='p';Activity='a';Role='Delivery';Status='Succeeded';Bytes=100;Seconds=5;QueueSeconds=0}
                @{EndUtc=[datetime]::UtcNow.Date.AddDays(-$n); Pipeline=@{Copies=@($copy)}}
            }
            $days[0].Pipeline.Copies[0].Bytes=0
            $days[0].Pipeline.Copies[0].QueueSeconds=4
            $r=Get-SHIRTransferAnomaly $days[0] $days[1..7]
            $r.Direction | Should -Be @('Lower','Higher')
            $days[1].Pipeline.Copies[0].Role='Archive'
            Get-SHIRTransferAnomaly $days[0] $days[1..7] | Should -BeNullOrEmpty
            $days[0].Pipeline.Incomplete=$true
            Get-SHIRTransferAnomaly $days[0] $days | Should -BeNullOrEmpty
        }
    }
}

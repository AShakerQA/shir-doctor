Describe 'VM independent metrics' {
    InModuleScope SHIRDoctor {
        It 'uses named batches and calculates nearest rank CPU and independent memory' {
            Mock Invoke-SHIRRead {
                if ($Command -eq 'Get-AzVM') {return @{}}
                foreach ($n in $Arguments.MetricName) {
                    $points = 1..20 | ForEach-Object { @{TimeStamp=$Arguments.StartTime.AddMinutes($_);Average=$_;Total=2} }
                    [pscustomobject]@{Name=@{Value=$n};Data=$points}
                }
            }
            $vm=Get-SHIRVMHealth rg vm -Context @{}
            $vm.AverageCPU | Should -Be 10.5
            $vm.P95CPU | Should -Be 19
            $vm.AvailableMemory.MinBytes | Should -Be 1
            $vm.IO['Network In Total'].Bytes | Should -Be 40
            Should -Invoke Invoke-SHIRRead -Times 4 -Exactly
        }
        It 'flags but does not invent a cause for flat runtime CPU' {
            $m=@{Name='CpuPercentage';Points=@(1..60|ForEach-Object {@{TimeStamp=[datetime]::Today.AddMinutes($_);Average=50}})}
            (Test-SHIRHealth @($m) -VM @{PeakCPU=20}).Cautions.Count | Should -Be 2
        }
    }
}

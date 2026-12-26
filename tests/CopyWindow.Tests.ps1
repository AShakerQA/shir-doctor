Describe 'Overlapping minute observations' {
    It 'matches half-open boundaries and requires all paired minutes' {
        $t=[datetime]::UtcNow.Date
        $cache=@{'Percentage CPU'=@{$t=85};'Available Memory Bytes'=@{$t=1GB}}
        $c=@{StartUtc=$t.AddSeconds(30);EndUtc=$t.AddMinutes(1)}
        (Get-SHIRCopyWindow $c $cache).Signal | Should -Be HighCPU
        (Get-SHIRCopyWindow $c $cache -CPUWarning 90).Signal | Should -Be NoThresholdCrossed
        (Get-SHIRCopyWindow $c $cache -MemoryFloorMB 2000).Signal | Should -Be CPUAndMemory
        (Get-SHIRCopyWindow $c $cache -MemoryFloorMB 2000 -CPUWarning 90).Signal | Should -Be LowMemory
        $c.EndUtc=$t.AddSeconds(61)
        (Get-SHIRCopyWindow $c $cache).Signal | Should -Be Unknown
        $c.EndUtc=$t
        (Get-SHIRCopyWindow $c $cache).Minutes | Should -BeNullOrEmpty
    }
    It 'keeps the cache private and drops stale samples after failed reads' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {throw 'offline'}
        $cache=@{'Percentage CPU'=@{old=1}}
        $null=Get-SHIRVMHealth rg vm -Context @{} -MinuteCache $cache
        $cache.Count | Should -Be 0
    }
}

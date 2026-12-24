Describe 'Get-SHIRBottleneck' {
    It 'requires time alignment and distinguishes snapshot capacity' {
        $time = [datetime]::UtcNow
        $series = foreach ($key in 'CpuPercentage','QueueLength','AvailableMemory') {
            @{Name=$key;Points=@(@{Average=90;TimeStamp=$time})}
        }
        $r = Get-SHIRBottleneck $series @(@{Limit=4;Jobs=4},@{Limit=4;Jobs=0},@{})
        $r.State -join ',' | Should -Be 'Pressure,Pressure,Full,Available,Unknown'
        $series[0].Points[0].TimeStamp = $time.AddMinutes(1)
        $series[1].Points[0].Average = 0
        (Get-SHIRBottleneck $series).State -join ',' | Should -Be 'Unknown,NoOverlap'
    }
}

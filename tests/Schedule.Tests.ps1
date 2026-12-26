Describe 'Expected factory updates' {
    It 'distinguishes gaps, failures, deadlines, durations and delivery counts' {
        $start=[datetime]::UtcNow.Date.AddDays(-1)
        $p=@{WindowStart=$start;ObservedRuns=@();Incomplete=$false}
        $s=@{name='a';expectedRuns=1;deadlineUtc='07:00';maximumDurationMinutes=30;minimumFilesWritten=1}
        (Get-SHIRServiceLevel $p $s).State | Should -Be Missing
        $run=[pscustomobject]@{Pipeline='a';Status='Succeeded';Start=$start;End=$start.AddMinutes(30);RunId='1'}
        $p.ObservedRuns=@($run)
        (Get-SHIRServiceLevel $p $s).State | Should -Be Unknown
        $p.Copies=@([pscustomobject]@{RunId='1';Role='Delivery';FilesWritten=0;Status='Succeeded'})
        (Get-SHIRServiceLevel $p $s).State | Should -Be TooFewFiles
        $p.Copies[0].FilesWritten=1
        (Get-SHIRServiceLevel $p $s).State | Should -Be Met
        $run.End=$start.AddHours(1)
        (Get-SHIRServiceLevel $p $s).State | Should -Be TooSlow
        $run.End=$start.AddHours(8)
        (Get-SHIRServiceLevel $p $s).State | Should -Be Late
        $run.Status='Failed'
        (Get-SHIRServiceLevel $p $s).State | Should -Be Failed
        $p.Incomplete=$true
        (Get-SHIRServiceLevel $p $s).State | Should -Be Unknown
        { Get-SHIRServiceLevel $p @($s,$s) } | Should -Throw '*distinct*'
        $s.deadlineUtc='24:00'
        { Get-SHIRServiceLevel $p $s } | Should -Throw '*UTC*'
    }
    It 'withholds a verdict after a failed factory read' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {throw 'offline'}
        $r=Invoke-SHIRDailyReport rg f ir -Context @{Subscription=@{Id='s'}} -IncludePipeline -PipelineSchedule @(@{name='a';expectedRuns=1}) -EndUtc ([datetime]::UtcNow.Date)
        $r.ServiceLevels[0].State | Should -Be Unknown
        $r.Complete | Should -BeFalse
        Export-SHIRReport $r "$TestDrive/day.html" Html
        Get-Content "$TestDrive/day.html" -Raw | Should -Match 'Daily factory service levels'
    }
}

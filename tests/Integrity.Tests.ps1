Describe 'Minute integrity' {
    InModuleScope SHIRDoctor {
        BeforeEach { $t = [datetime]::UtcNow.Date }
        It 'requires 57 independent observations: <count>' -ForEach @(1,56,57,60 | ForEach-Object { @{count=$_} }) {
            $points = @(1..$count | ForEach-Object { @{TimeStamp=$t.AddMinutes(-$_);Average=1} })
            $m = @{Name='QueueLength';Points=$points*2}
            $a = Test-SHIRHealth @($m) -ExpectedSamples 57 -WindowStart $t.AddHours(-1) -WindowEnd $t
            $a.Summary[3].Samples | Should -Be $count
            ($a.Missing -contains 'QueueLength') | Should -Be ($count -lt 57)
        }
        It 'excludes invalid <v>' -ForEach @(-1,101,[double]::NaN,[double]::PositiveInfinity,'oops',$true | ForEach-Object { @{v=$_} }) {
            $s = Get-SHIRValidatedSeries CpuPercentage @(@{Average=$v;TimeStamp=$t})
            $s.Invalid | Should -Be 1
        }
        It 'does not re-admit conflicts or out-of-window samples' {
            $p = 1,2,1 | ForEach-Object { @{TimeStamp=$t;Average=$_} }
            $p += @{TimeStamp=$t.AddMinutes(1);Average=1}
            $p += @{TimeStamp=$t.AddMinutes(-1);Average=1}
            $s = Get-SHIRValidatedSeries QueueLength $p $t $t.AddMinutes(1)
            $s.Minutes.Count | Should -Be 0
            $s.Invalid | Should -Be 1
        }
        It 'preserves outage despite CPU failure and counts I/O once' {
            Mock Invoke-SHIRRead {
                if ($Command -eq 'Get-AzVM') {return @{Statuses=@{Code='PowerState/deallocated'}}}
                if ($Arguments.MetricName -eq 'Percentage CPU') {throw 'sensitive'}
                @{Data=@(@{TimeStamp=$Arguments.StartTime;Total=9})*60}
            }
            $v = Get-SHIRVMHealth rg vm -Context @{}
            (Test-SHIRHealth -VM $v).Health | Should -Be Critical
            $v.IO['Disk Read Bytes'].Bytes | Should -Be 9
            $v.CollectionErrors.Code | Should -Be CollectionFailed
            $v | ConvertTo-Json -Depth 5 | Should -Not -Match sensitive
        }
        It 'rejects nonpositive memory as bottleneck evidence' {
            $m = @(@{Name='AvailableMemory';Points=@{TimeStamp=$t;Average=0}},@{Name='QueueLength';Points=@{TimeStamp=$t;Average=1}})
            (Get-SHIRBottleneck $m)[1].State | Should -Be Unknown
        }
        It 'rejects invalid memory history independently of queue' {
            $reports = 0..7 | ForEach-Object {
                $rows = foreach ($name in 'AvailableMemory','QueueLength') {
                    [pscustomobject]@{Name=$name;Verified=$true;Definition='minute-v1';Samples=1440;Min=5;Mean=5}
                }
                @{Hours=24;Runtime='ir';Target='a';EndUtc=$t.AddDays(-$_);Assessment=@{Summary=$rows}}
            }
            $reports[3].Assessment.Summary[0].Min=0
            (Compare-SHIRBaseline $reports[0] $reports).State -join ',' | Should -Be 'Unknown,Stable'
        }
    }
}
Describe 'Incomplete telemetry' {
    InModuleScope SHIRDoctor {
        It 'rejects malformed timestamps and ignores null values' {
            $s = Get-SHIRValidatedSeries QueueLength @(@{Average=1},@{TimeStamp='invalid';Average=1},@{Average=$null})
            $s.Invalid | Should -Be 2
            $s.Minutes.Count | Should -Be 0
        }
        It 'preserves other observations when <metric> is inaccessible' -ForEach @('Power','Disk Read Bytes','Disk Write Bytes','Network In Total','Network Out Total' | ForEach-Object {@{metric=$_}}) {
            Mock Invoke-SHIRRead {
                if ($Command -eq 'Get-AzVM') {
                    if ($metric -eq 'Power') {throw 'private'}
                    return @{Statuses=@{Code='PowerState/running'}}
                }
                if ($Arguments.MetricName -eq $metric) {throw 'private'}
                @{Data=@(@{TimeStamp=$Arguments.StartTime;Average=50;Total=10})}
            }
            $vm = Get-SHIRVMHealth rg vm -Context @{}
            $vm.PeakCPU | Should -Be 50
            $vm.CollectionErrors.Metric | Should -Contain $metric
        }
        It 'recognises <state> and missing status' -ForEach @('Limited','Upgrading','' | ForEach-Object {@{state=$_}}) {
            $a = Test-SHIRHealth -Nodes @(@{Status=$state})
            if ($state) {$a.Warnings | Should -Contain 'Degraded node'}
            else {$a.Missing | Should -Contain 'Node status'}
        }
        It 'detects a queue warning and zero available nodes' {
            $a=Test-SHIRHealth @(@{Name='QueueLength';Points=@{Average=10}},@{Name='AvailableNodeNumber';Points=@{Average=0}})
            $a.Health | Should -Be Critical
            $a.Warnings | Should -Contain 'Queue threshold reached'
        }
        It 'marks conflicting VM readings invalid' {
            Mock Invoke-SHIRRead {
                if ($Command -eq 'Get-AzVM') {return @{}}
                @{Data=@(@{TimeStamp=$Arguments.StartTime;Average=5},@{TimeStamp=$Arguments.StartTime;Average=6})}
            }
            (Get-SHIRVMHealth rg vm -Context @{}).CollectionErrors.Code | Should -Contain InvalidSamples
        }
        It 'validates <name> even for negative observations' -ForEach @('AvailableMemory','AvailableNodeNumber','AverageTaskPickupDelay','QueueLength','Disk Read Bytes','Network In Total'|ForEach-Object {@{name=$_}}) {
            (Get-SHIRValidatedSeries $name @(@{TimeStamp=[datetime]::UtcNow;Average=-1})).Invalid | Should -Be 1
        }
    }
}

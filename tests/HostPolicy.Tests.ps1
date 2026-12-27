Describe 'Incomplete host observations and policy limits' {
    It 'requires a consistent CPU profile for a pass without losing a known peak breach' {
        $policy = @{thresholds=@{cpuWarningPercent=80}}
        $vm = @{CPUSamples=60; PeakCPU=80; P95CPU=75; AverageCPU=40}
        $r = @{Hours=1; VM=$vm}
        foreach ($field in 'AverageCPU', 'P95CPU') {
            $original = $vm[$field]
            (Test-SHIRPolicy $r $policy).State | Should -Be Pass
            $vm[$field] = 95
            $result = Test-SHIRPolicy $r $policy
            $result.State | Should -Be Unknown
            $result.Observed | Should -BeNullOrEmpty
            $vm.PeakCPU = 81
            $result = Test-SHIRPolicy $r $policy
            $result.State | Should -Be Breach
            $result.Observed | Should -Be 81
            $vm.PeakCPU = 80
            $vm[$field] = $original
        }
    }

    It 'only approves a plausible numeric VM peak with enough distinct minutes' {
        $policy = @{thresholds=@{cpuWarningPercent=80}}
        $vm = @{CPUSamples=57; PeakCPU=80}
        $r = @{Hours=1; VM=$vm}
        (Test-SHIRPolicy $r $policy).State | Should -Be Pass
        foreach ($invalid in '100', -1, 101, $true, [double]::NaN, [double]::PositiveInfinity) {
            $vm.PeakCPU = $invalid
            (Test-SHIRPolicy $r $policy).State | Should -Be Unknown
        }
        $vm.PeakCPU = 80
        foreach ($count in '60', 0, 56, 59.5, 61) {
            $vm.CPUSamples = $count
            (Test-SHIRPolicy $r $policy).State | Should -Be Unknown
        }
        $vm.CPUSamples = 56
        $vm.PeakCPU = 80.001
        (Test-SHIRPolicy $r $policy).State | Should -Be Breach
    }

    It 'requires numeric guest minima and boolean coverage, including standalone inputs' {
        $memory = @{Signal='Memory'; Sufficient=$true; MinimumMB=1024}
        $disk = @{Signal='Disk'; Volume='C:'; Sufficient=$true; MinimumMB=1024}
        $r = @{Guest=@{Counters=@($memory,$disk)}}
        $policy = @{thresholds=@{minimumMemoryMB=1024;minimumDiskFreeGB=1}}
        foreach ($invalid in '1024', $null, -1, [double]::NaN, $true) {
            $memory.MinimumMB = $disk.MinimumMB = $invalid
            @(Test-SHIRPolicy $r $policy -GuestVolumes C: | Where-Object State -EQ Unknown).Count | Should -Be 2
        }
        $memory.MinimumMB = $disk.MinimumMB = 1024
        $memory.Sufficient = $disk.Sufficient = 'false'
        @(Test-SHIRPolicy $r $policy -GuestVolumes C: | Where-Object State -EQ Unknown).Count | Should -Be 2
        $memory.Sufficient = $disk.Sufficient = $true
        @(Test-SHIRPolicy $r $policy -GuestVolumes c: | Where-Object State -EQ Pass).Count | Should -Be 2
    }

    It 'requires the observed parent before granting a queue policy pass' {
        $p = @{
            FactoryRuns=1;FactorySucceeded=1;FactoryFailures=0;FactoryInProgress=0;FactoryCancelled=0
            ObservedRuns=@(@{RunId='a';Status='Succeeded';Pipeline='Send'})
            Copies=@(@{RunId='a';Pipeline='Send';Status='Succeeded';QueueSeconds=30})
        }
        $policy = @{thresholds=@{maximumQueueSeconds=30}}
        (Test-SHIRPolicy @{Pipeline=$p} $policy).State | Should -Be Pass
        $p.Copies[0].RunId = 'other'
        (Test-SHIRPolicy @{Pipeline=$p} $policy).State | Should -Be Unknown
    }

    InModuleScope SHIRDoctor {
        BeforeEach {
            $options = @{
                Context=@{Subscription=@{Id=[guid]::NewGuid()}}; EndUtc=[datetime]::new(2026,7,1,1,0,0,[DateTimeKind]::Utc)
                LookbackHours=1; VMName='vm'; IncludeGuestMetrics=$true; WorkspaceId=[guid]::NewGuid()
                Policy=@{thresholds=@{minimumDiskFreeGB=2;minimumMemoryMB=1024;cpuWarningPercent=80}}
            }
            $diskMB = 2048
            $extra = @()
            $cpuMinutes = 60
            $peak = 80
            Mock Invoke-SHIRRead {
                switch ($Command) {
                    Get-AzVM { @{Statuses=@(@{Code='PowerState/running'})} }
                    Get-AzVMExtension { return }
                    Get-AzMetric {
                        foreach ($name in $Arguments.MetricName) {
                            $isCPU = $name -eq 'Percentage CPU'
                            $count = if ($isCPU) { $cpuMinutes } else { 60 }
                            [pscustomobject]@{Name=$name; Data=@(for ($i=0; $i -lt $count; $i++) {
                                $avg = if ($isCPU -and !$i) { $peak } else { 1 + $i % 2 }
                                @{TimeStamp=$Arguments.StartTime.AddMinutes($i);Average=$avg;Total=0}
                            })}
                        }
                    }
                    Invoke-AzOperationalInsightsQuery {
                        if ($Arguments.Query -like 'Perf*') {
                            @{Results=@(
                                @{Signal='Disk';Volume='C:';MinimumMB=$diskMB;Samples=60;Latest='2026-07-01T00:59:00Z'}
                                @{Signal='Memory';MinimumMB=2048;Samples=60;Latest='2026-07-01T00:59:00Z'}
                            )}
                        } else { @{Results=$extra} }
                    }
                    default { @{Nodes=@(@{NodeName='a';Status='Online';ConcurrentJobsRunning=0;ConcurrentJobsLimit=3})} }
                }
            }
        }

        It 'retains a low selected drive and the gap for a different missing drive' {
            $ok = Invoke-SHIRDailyReport rg f ir @options -GuestVolumes C:
            Test-SHIRGate $ok -StrictTelemetry | Should -BeTrue
            $missing = Invoke-SHIRDailyReport rg f ir @options -GuestVolumes C:,D:
            ($missing.PolicyResults | Where-Object Rule -EQ minimumDiskFreeGB).State | Should -Be Unknown
            Test-SHIRGate $missing -StrictTelemetry -AllowPartial | Should -BeTrue

            $diskMB = 1024
            $r = Invoke-SHIRDailyReport rg f ir @options -GuestVolumes D:,C:
            $r.Gaps | Should -Contain 'Policy evidence'
            $disk = $r.PolicyResults | Where-Object Rule -EQ minimumDiskFreeGB
            $disk.State | Should -Be Breach
            $disk.Observed | Should -Be 1
            Export-SHIRReport $r "$TestDrive/disk.json"
            $saved = Get-Content "$TestDrive/disk.json" -Raw | ConvertFrom-Json
            Test-SHIRGate $saved -StrictTelemetry -AllowPartial | Should -BeFalse
            $disk.State = 'Unknown'
            $disk.Observed = $null
            Test-SHIRGate $r -AllowPartial | Should -BeFalse
        }

        It 'keeps sparse minima even when another source appears healthy' {
            $extra = @(
                @{Signal='Memory';MinimumMB=256;Samples=1;Latest='2026-07-01T00:59:00Z'}
                @{Signal='Disk';Volume='C:';MinimumMB=0;Samples=1;Latest='2026-07-01T00:59:00Z'}
            )
            $r = Invoke-SHIRDailyReport rg f ir @options -GuestVolumes C:
            $r.Gaps | Should -Contain 'Guest Memory'
            $r.Gaps | Should -Contain 'Guest Disk'
            @($r.PolicyResults | Where-Object State -EQ Breach).Count | Should -Be 2
            ($r.PolicyResults | Where-Object Rule -EQ minimumDiskFreeGB).Observed | Should -Be 0
            Test-SHIRGate $r -AllowPartial -StrictTelemetry | Should -BeFalse
        }

        It 'blocks a known CPU breach during sparse VM collection even at Critical severity' {
            $cpuMinutes = 56
            $peak = 90
            $r = Invoke-SHIRDailyReport rg f ir @options -GuestVolumes C:
            $r.Assessment.Health | Should -Be Warning
            $r.Gaps | Should -Contain 'VM CPU'
            ($r.PolicyResults | Where-Object Rule -EQ cpuWarningPercent).State | Should -Be Breach
            Test-SHIRGate $r -AllowPartial | Should -BeFalse
        }
    }
}

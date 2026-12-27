Describe 'Consistent guest evidence from collection through policy and JSON replay' {
    InModuleScope SHIRDoctor {
        BeforeEach {
            $options = @{
                Context=@{Subscription=@{Id=[guid]::NewGuid()}}
                EndUtc=[datetime]::new(2026,1,2,0,0,0,[DateTimeKind]::Utc)
                VMName='vm'; VMResourceGroup='rg-é'; LookbackHours=1
                IncludeGuestMetrics=$true; WorkspaceId=[guid]::NewGuid()
                Policy=@{thresholds=@{minimumMemoryMB=1024;minimumDiskFreeGB=1}}
            }
            $memory = @{Signal='Memory'; MinimumMB=2048; Samples=60; Latest='2026-01-01T23:59:00Z'}
            $disk = @{Signal='Disk'; Volume='c:'; MinimumMB=2048; Samples=60; Latest='2026-01-01T23:59:00Z'}
            $primary = @($memory,$disk)
            $fallback = @()
            $multiple = $false
            Mock Invoke-SHIRRead {
                switch ($Command) {
                    Get-AzVM { @{Statuses=@(@{Code='PowerState/running'})} }
                    Get-AzVMExtension { return }
                    Get-AzMetric {
                        foreach ($name in $Arguments.MetricName) {
                            @{Name=$name; Data=@(foreach ($i in 1..60) {
                                @{TimeStamp=$Arguments.EndTime.AddMinutes(-$i);Average=1+$i%2;Total=0}
                            })}
                        }
                    }
                    Invoke-AzOperationalInsightsQuery {
                        if ($multiple) { @{Results=@($memory)}; @{Results=@($disk)} }
                        elseif ($Arguments.Query.StartsWith('Perf')) { @{Results=$primary} }
                        else { @{Results=$fallback} }
                    }
                    default { @{Nodes=@(@{NodeName='worker';Status='Online';ConcurrentJobsRunning=0;ConcurrentJobsLimit=4})} }
                }
            }
        }

        It 'keeps legitimate mount points separate and rechecks both JSON shapes against the original window' {
            $other = $disk.Clone()
            $other.Volume = '/data'
            $other.MinimumMB = 0
            $primary += $other
            $r = Invoke-SHIRDailyReport rg adf ir @options -GuestVolumes C: -GuestDiskFloorMB 1024
            $r.Components.Guest | Should -Be Observed
            $r.Guest.Counters.Count | Should -Be 3
            $r.GuestViolations | Should -BeNullOrEmpty
            $json = $r | ConvertTo-Json -Depth 16
            foreach ($asTable in $false,$true) {
                $day = $json | ConvertFrom-Json -AsHashtable:$asTable
                Test-SHIRGate $day -StrictTelemetry | Should -BeTrue
                (Test-SHIRPolicy $day $options.Policy -GuestVolumes c:).State | Should -Be @('Pass','Pass')
                foreach ($row in $day.Guest.Counters) { $row.Samples = 1 }
                (Test-SHIRPolicy $day $options.Policy -GuestVolumes C:).State | Should -Be @('Unknown','Unknown')
                Test-SHIRGate $day -AllowPartial | Should -BeFalse
                (Get-SHIRCoverage $day $false | Where-Object Signal -EQ GuestDisk).State | Should -Be Unreliable
                foreach ($row in $day.Guest.Counters) { $row.MinimumMB = 512 }
                (Test-SHIRPolicy $day $options.Policy -GuestVolumes C:).State | Should -Be @('Breach','Breach')
            }
        }

        It 'rebuilds guest findings from the measured minima and validates stored claims on both JSON paths' {
            foreach ($minimum in 2048,512) {
                $memory.MinimumMB = $disk.MinimumMB = $minimum
                $day = Invoke-SHIRDailyReport rg adf ir @options -GuestVolumes C: -GuestMemoryFloorMB 1024 -GuestDiskFloorMB 1024
                $json = $day | ConvertTo-Json -Depth 16
                foreach ($table in $true,$false) {
                    $r = $json | ConvertFrom-Json -AsHashtable:$table
                    $breach = $minimum -lt 1024
                    Test-SHIRGate $r -StrictTelemetry -FailOn Warning | Should -Be (!$breach)
                    $r.Findings = @(@{RuleId='VM001';Severity='Warning';Title='Stale guest warning'})
                    $views = @(
                        (Format-SHIRAttention $r $true) -join ''
                        (ConvertTo-SHIRMarkdown $r) -join ''
                    )
                    foreach ($view in $views) {
                        $view | Should -Not -Match 'Stale guest warning'
                        ($view -match 'VM001') | Should -Be $breach
                        ($view -match 'VM002') | Should -Be $breach
                    }
                    if ($breach) { $r.GuestViolations = @() }
                    else { $r.GuestViolations = @(@{Signal='Memory';ThresholdMB=1024;MinimumMB=20}) }
                    $ids = @(Get-SHIRFinding $r | ForEach-Object RuleId)
                    ($ids -contains 'VM001') | Should -Be $breach
                    ($ids -contains 'VM002') | Should -Be $breach
                    $policy = @(Test-SHIRPolicy $r $options.Policy -GuestVolumes C:)
                    ($policy.State -contains 'Breach') | Should -Be $breach
                    Test-SHIRGate $r -AllowPartial | Should -BeFalse
                }
            }
        }

        It 'keeps custom guest findings for standalone presentations without a daily profile' {
            $standalone = @{Findings=@(@{RuleId='VM001';Severity='Warning';Title='Custom guest warning'})}
            (Get-SHIRSupportedFinding $standalone).Title | Should -Be 'Custom guest warning'
        }

        It 'requires each drive for policy-only and warning coverage and preserves a measured breach' {
            $noDrive = Invoke-SHIRDailyReport rg adf ir @options
            ($noDrive.Coverage | Where-Object Signal -EQ GuestDisk).State | Should -Be Partial
            ($noDrive.PolicyResults | Where-Object Rule -EQ minimumDiskFreeGB).State | Should -Be Unknown
            foreach ($floor in 0,1024) {
                $r = Invoke-SHIRDailyReport rg adf ir @options -GuestVolumes 'C:, D:' -GuestDiskFloorMB $floor
                ($r.Coverage | Where-Object Signal -EQ GuestDisk).State | Should -Be Partial
                ($r.PolicyResults | Where-Object Rule -EQ minimumDiskFreeGB).State | Should -Be Unknown
                Test-SHIRGate $r -AllowPartial | Should -BeTrue
            }
            $low = $disk.Clone()
            $low.Volume = 'C:'
            $low.MinimumMB = 0
            $fallback = @($low)
            $r = Invoke-SHIRDailyReport rg adf ir @options -GuestVolumes C:,D: -GuestDiskFloorMB 1024
            $r.GuestViolations.MinimumMB | Should -Be 0
            ($r.PolicyResults | Where-Object Rule -EQ minimumDiskFreeGB).State | Should -Be Breach
            ($r.Coverage | Where-Object Signal -EQ GuestDisk).State | Should -Be Partial
            Test-SHIRGate $r -AllowPartial | Should -BeFalse
        }

        It 'prevents multiple responses from combining into one complete guest query' {
            $multiple = $true
            $r = Invoke-SHIRDailyReport rg adf ir @options -GuestVolumes C:
            $r.Guest.QueryErrors.Count | Should -Be 2
            $r.Guest.Counters | Should -BeNullOrEmpty
            $r.PolicyResults.State | Should -Be @('Unknown','Unknown')
            Test-SHIRGate $r -AllowPartial | Should -BeFalse
        }

        It 'rejects malformed signal and volume identities before crediting a selected drive' {
            foreach ($wrong in 'memory', "Mem$([char]0x200b)ory", "C$([char]0x200b):", "C$([char]::ConvertFromUtf32(0xe0001)):") {
                $extra = $disk.Clone()
                $extra.MinimumMB = 512
                if ($wrong.StartsWith('C')) { $extra.Volume = $wrong }
                else { $extra.Signal = $wrong }
                $primary = @($memory,$disk,$extra)
                $r = Invoke-SHIRDailyReport rg adf ir @options -GuestVolumes C: -GuestDiskFloorMB 1024
                $r.Guest.QueryErrors.Perf | Should -Be InvalidGuestEvidence
                $r.GuestViolations | Should -BeNullOrEmpty
                $r.PolicyResults.State | Should -Not -Contain Pass
                Test-SHIRGate $r -AllowPartial | Should -BeFalse
            }
        }

        It 'rejects duplicate groups in either order while retaining a valid independent low reading' {
            $conflict = $disk.Clone()
            $conflict.MinimumMB = 4096
            $low = $memory.Clone()
            $low.MinimumMB = 128
            $fallback = @($low)
            foreach ($primary in @($disk,$conflict), @($conflict,$disk)) {
                $r = Invoke-SHIRDailyReport rg adf ir @options -GuestVolumes C: -GuestMemoryFloorMB 1024
                $r.Guest.QueryErrors.Perf | Should -Be InvalidGuestEvidence
                $r.Guest.Counters.Count | Should -Be 1
                $r.GuestViolations.MinimumMB | Should -Be 128
                $r.PolicyResults.State | Should -Be @('Unknown','Breach')
                Test-SHIRGate $r -AllowPartial | Should -BeFalse
            }
        }

        It 'withholds the whole contradictory source on replay regardless of which duplicate is low' {
            $other = $memory.Clone()
            $other.MinimumMB = 128
            $fallback = @($other)
            $r = Invoke-SHIRDailyReport rg adf ir @options -GuestVolumes C:
            $duplicate = $r.Guest.Counters[1].PSObject.Copy()
            $duplicate.MinimumMB = 0
            $base = $r.Guest.Counters
            foreach ($rows in (@($duplicate) + $base), ($base + @($duplicate))) {
                $r.Guest.Counters = $rows
                (Test-SHIRPolicy $r $options.Policy -GuestVolumes C:).State | Should -Be @('Unknown','Breach')
                Test-SHIRGate $r -AllowPartial | Should -BeFalse
            }
        }

        It 'rejects altered names, stale timestamps, duplicate groups and inconsistent source states after collection' {
            $json = Invoke-SHIRDailyReport rg adf ir @options -GuestVolumes C: | ConvertTo-Json -Depth 16
            foreach ($change in @(
                { $r.Guest = @($r.Guest) }
                { $r.Guest.Counters[0] = @($r.Guest.Counters[0]) }
                { $r.Guest.Counters[0].Signal = 'memory' }
                { $r.Guest.Counters[1].Volume = "C$([char]0x200b):" }
                { $r.Guest.Counters[0].Latest = $r.StartUtc }
                { $r.Guest.Counters += $r.Guest.Counters[0] }
                { $r.Guest.Sources.Perf = 'NoData' }
                { $r.Guest.StartUtc = $r.EndUtc }
            )) {
                $r = $json | ConvertFrom-Json -AsHashtable
                & $change
                (Test-SHIRPolicy $r $options.Policy -GuestVolumes C:).State | Should -Not -Contain Pass
                Test-SHIRGate $r -AllowPartial | Should -BeFalse
            }
        }

        It 'shares the resource group contract with health files and fleet targets' {
            $path = "$TestDrive/health.json"
            @{Schema=1;ResourceGroupName='rg-é';DataFactoryName='adf';IntegrationRuntimeName='runtime';VMResourceGroup='rg-東京'} |
                ConvertTo-Json | Set-Content -LiteralPath $path
            $cfg = Import-SHIRConfiguration $path
            $target = @{group=$cfg.ResourceGroupName;factory='adf';runtime='runtime';vm='vm';vmGroup=$cfg.VMResourceGroup}
            { Assert-SHIRFleetTarget @($target) 'other' } | Should -Not -Throw
            $r = Invoke-SHIRDailyReport rg adf ir @options -GuestVolumes C:
            $r.Complete | Should -BeTrue
            Should -Invoke Invoke-SHIRRead -Times 2 -Exactly -ParameterFilter { $Arguments.Query -like '*/resourceGroups/rg-é/*' }
        }

        It 'rejects invisible option names and invalid policy selectors before any provider call' {
            $target = @{group='rg';factory='adf';runtime='other';"v$([char]0x200b)m"='vm'}
            $rates = @{CurrentHourlyRate=1;AlternativeHourlyRate=2;Currency='GBP';"Month$([char]0x200b)lyHours"=48}
            { Invoke-SHIRDailyReport rg adf ir @options -FleetTargets @($target) } | Should -Throw '*fleet*'
            { Invoke-SHIRDailyReport rg adf ir @options -CostScenario $rates } | Should -Throw '*scenario*'
            $wrong = @{Thresholds=@{minimumMemoryMB=1024}}
            { Test-SHIRPolicy @{} $wrong } | Should -Throw '*thresholds*'
            { Test-SHIRPolicy @{} ($wrong | ConvertTo-Json | ConvertFrom-Json -AsHashtable) } | Should -Throw '*thresholds*'
            { Invoke-SHIRDailyReport rg adf ir @options -GuestVolumes "C$([char]0x200b):" } | Should -Throw '*drive*'
            Should -Invoke Invoke-SHIRRead -Times 0 -Exactly
        }
    }
}

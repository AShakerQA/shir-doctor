Describe 'Cross-checking historical values against their supporting observations' {
    InModuleScope SHIRDoctor {
        BeforeEach {
            $end = [datetime]::new(2026,7,2,0,0,0,[DateTimeKind]::Utc)
            $days = foreach ($age in 0..7) {
                $stamp = $end.AddDays(-$age)
                [pscustomobject]@{
                    Schema=2; ModuleVersion='2.35.3'; Hours=24; StartUtc=$stamp.AddDays(-1); EndUtc=$stamp
                    Target='s/rg/f'; Runtime='ir'; Complete=$true; Gaps=@()
                    Requested=@{Capacity=$false; Pipeline=$true; VM=$false; Guest=$false; History=$false}
                    Nodes=@(@{Name='a'; Status='Online'; Limit=2; Jobs=0}); Guest=$null; VM=$null
                    Availability=@{ObservedPercent=100; OnlineMinutes=1440; MixedMinutes=0; ZeroMinutes=0; UnobservedMinutes=0; Periods=@()}
                    Assessment=@{Health='Healthy'; Missing=@(); Cautions=@(); Critical=@(); Warnings=@(); Summary=@()}
                    Pipeline=@{
                        WindowBasis='LastUpdated'; Incomplete=$false; SuccessfulCopies=1; FailedCopies=0; CopiesWithBytes=1; TimedCopies=1
                        FactoryRuns=1; FactoryFailures=0; FactorySucceeded=1; FactoryCancelled=0; FactoryInProgress=0
                        RunsSelected=1; RunsInspected=1; RunsNotSelected=0; RunsFailedToInspect=0
                        ObservedRuns=@(@{Status='Succeeded'; RunId='one'; Pipeline='p'})
                        Copies=@(@{Status='Succeeded'; RunId='one'; Pipeline='p'; Activity='copy'; Bytes=1GB; Seconds=1024})
                        SuccessPercent=100; SuccessfulCopyBytes=1GB; WeightedBytesPerSecond=1MB; P95CopySeconds=1024
                    }
                }
            }
            $today = $days[0]
            $prior = $days[1..7]
        }

        It 'does not turn one inflated saved write rate into an ADF002 warning' {
            $path = Save-SHIRHistory $prior[0] $TestDrive
            $saved = Get-Content $path -Raw | ConvertFrom-Json
            $saved.Pipeline.WeightedBytesPerSecond = 8MB
            Export-SHIRReport $saved $path
            $prior[0] = Import-SHIRHistory $TestDrive $end
            $trend = Get-SHIRTrend $today $prior | Where-Object Name -EQ WeightedBytesPerSecond
            $trend.State | Should -Be Unknown
            $trend.Days | Should -Be 6
            @(Get-SHIRFinding @{Trends=@($trend)}).RuleId | Should -Not -Contain ADF002
            $board = Get-SHIRDashboard $today $prior 7
            $board.Rows[-2].Rate | Should -BeNullOrEmpty
            $board.Rows[-2].GiB | Should -Be 1
            $prior[0].Pipeline.WeightedBytesPerSecond | Should -Be 8MB
            $prior[0].Pipeline.WeightedBytesPerSecond = 1MB
            (Get-SHIRTrend $today $prior | Where-Object Name -EQ WeightedBytesPerSecond).State | Should -Be Stable
        }

        It 'withholds only inconsistent counts, percentiles and totals from the dashboard, forecast and trend' {
            $prior[0].Pipeline.SuccessfulCopyBytes = 20GB
            $prior[1].Pipeline.SuccessPercent = 0
            $prior[2].Pipeline.P95CopySeconds = 9
            $prior[3].Availability.ObservedPercent = 0
            $board = Get-SHIRDashboard $today $prior 7
            $board.Rows[-2].GiB | Should -BeNullOrEmpty
            $board.Rows[-2].Rate | Should -Be 1
            $board.Rows[-3].Success | Should -BeNullOrEmpty
            $board.Rows[-5].Availability | Should -BeNullOrEmpty
            $board.Rows[-1].Success | Should -Be 100
            $board.Rows[-1].Availability | Should -Be 100
            (Get-SHIROutlook $today $prior 85 10)[2].State | Should -Be InsufficientEvidence
            $trend = Get-SHIRTrend $today $prior
            ($trend | Where-Object Name -EQ P95CopySeconds).Days | Should -Be 6
            ($trend | Where-Object Name -EQ WeightedBytesPerSecond).Days | Should -Be 7
            $prior[0].Pipeline.SuccessfulCopyBytes = 1GB
            (Get-SHIROutlook $today $prior 85 10)[2].Next | Should -Be 1
        }

        It 'keeps timed bytes separate from untimed writes, zero durations and failed copies' {
            $p = $prior[0].Pipeline
            $p.Copies += @(
                @{Status='Succeeded'; RunId='one'; Bytes=2GB; Seconds=0}
                @{Status='Succeeded'; RunId='one'; Bytes=1GB}
                @{Status='Failed'; RunId='one'; Bytes=1GB; Seconds=2048}
            )
            $p.CopiesWithBytes = $p.SuccessfulCopies = 3
            $p.FailedCopies = 1
            $p.SuccessfulCopyBytes = 4GB
            $board = Get-SHIRDashboard $today $prior 7
            $board.Rows[-2].Rate | Should -Be 1
            $board.Rows[-2].GiB | Should -Be 4
            (Get-SHIRTrend $today $prior | Where-Object Name -EQ P95CopySeconds).State | Should -Be Stable
            $p.TimedCopies = 2
            (Get-SHIRDashboard $today $prior 7).Rows[-2].Rate | Should -BeNullOrEmpty
        }

        It 'retains UTC positions through missing, shuffled, duplicate, incomplete and malformed hours' {
            $start = $prior[0].StartUtc
            $rows = foreach ($i in 4,2,3,3,1,5,6,7,8,9,24) {
                @{Name='QueueLength'; StartUtc=$start.AddHours($i); Samples=60; Mean=$i}
            }
            $rows[0].Mean = 'missing'
            $rows[1].StartUtc = '2026-06-30T03:00:00+01:00'
            $rows[5].Samples = 59
            $rows[6].Mean = -1
            $rows[7].Samples = '60'
            $rows[8].StartUtc = $start.AddMinutes(481)
            $prior[0] | Add-Member -NotePropertyName Hourly -NotePropertyValue $rows
            $folder = New-Item -ItemType Directory -Path "$TestDrive/hourly"
            $null = Save-SHIRHistory $prior[0] $folder.FullName
            $prior[0] = Import-SHIRHistory $folder.FullName $end
            $board = Get-SHIRDashboard $today $prior 7
            $today | Add-Member -NotePropertyName Dashboard -NotePropertyValue $board
            $path = Join-Path $TestDrive 'dashboard.html'
            { Export-SHIRReport $today $path -Format Html -ErrorAction Stop } | Should -Not -Throw
            (Get-Content $path -Raw) | Should -Match 'Mean queue by hour'
            $queue = $board.Rows[-2].Queue
            $queue.Count | Should -Be 24
            $queue[1] | Should -Be 1
            $queue[2] | Should -Be 2
            $queue[9] | Should -Be 9
            foreach ($i in 0,3,4,5,6,7,8) { $queue[$i] | Should -BeNullOrEmpty }
        }
    }
}

Describe 'Evidence shared by daily transfer consumers' {
    It 'reconciles saved write totals and copy duration without changing the independent queue policy' {
        $fixture = Get-Content "$PSScriptRoot/fixtures/daily-2.32.1.json" -Raw
        foreach ($asTable in $false,$true) {
            $report = $fixture | ConvertFrom-Json -AsHashtable:$asTable
            $pipeline = $report.Pipeline
            $pipeline | Add-Member -NotePropertyName P95CopySeconds -NotePropertyValue 140
            Test-SHIRGate $report -StrictTelemetry | Should -BeTrue
            foreach ($field in 'SuccessfulCopyBytes','CopiesWithBytes','P95CopySeconds') {
                $original = $pipeline.$field
                $pipeline.$field = 50000
                Test-SHIRGate $report -AllowPartial | Should -BeFalse
                (Test-SHIRPolicy $report @{thresholds=@{maximumQueueSeconds=2}}).State | Should -Be Pass
                Export-SHIRReport $report "$TestDrive/writes.html" Html -View Detailed
                $html = Get-Content "$TestDrive/writes.html" -Raw
                if ($field -eq 'P95CopySeconds') { $html | Should -Not -Match 'P95 copy' }
                else {
                    $html | Should -Match 'Inconsistent stage totals'
                    Export-SHIRReport $report "$TestDrive/writes.md" Markdown
                    Get-Content "$TestDrive/writes.md" -Raw | Should -Match 'Inconsistent write totals'
                }
                $pipeline.$field = $original
            }
            Test-SHIRGate $report -StrictTelemetry | Should -BeTrue
        }
    }

    InModuleScope SHIRDoctor {
        It 'withholds conflicting totals in the fleet table without losing the independent run count' {
            $day = @{Pipeline=@{FactoryRuns=1;Copies=@(@{Status='Succeeded';Bytes=10});SuccessfulCopyBytes=10;SuccessfulCopies=1}}
            (Get-SHIRFleetRow $day 'primary').Bytes | Should -Be 10
            $day.Pipeline.SuccessfulCopies = 2
            $row = Get-SHIRFleetRow $day 'primary'
            $row.Copies | Should -BeNullOrEmpty
            $row.Bytes | Should -BeNullOrEmpty
            $row.Runs | Should -Be 1
        }

        It 'keeps inspection error counts and escapes names across JSON representations' {
            $json = '{"Pipeline":{"Incomplete":true,"InspectionErrors":{"InvalidRunStatus":1,"<other>":2}}}'
            foreach ($asTable in $true, $false) {
                $report = $json | ConvertFrom-Json -AsHashtable:$asTable
                $html = (Format-SHIRTransferSection $report $true) -join ''
                $html | Should -Match 'InvalidRunStatus &middot; 1'
                $html | Should -Match '&lt;other&gt; &middot; 2'
                $html | Should -Not -Match '<other>'
            }
        }

        It 'checks a cached VM label against the recorded daily thresholds without changing the report' {
            $start = [datetime]::new(2026, 1, 15, 0, 0, 0, [DateTimeKind]::Utc)
            $copy = @{RunId='one'; Activity='Send'; Pipeline='daily'; StartUtc=$start; EndUtc=$start.AddMinutes(1)}
            $cache = @{'Percentage CPU'=@{$start=55};'Available Memory Bytes'=@{$start=2GB}}
            $r = @{
                Schema=2; Requested=@{VM=$true}; VMName='host'; VMResourceGroup='rg'
                ComparisonProfile='[85,55,10,0,0,"rg","host","",["worker:4"]]'
                Pipeline=@{Copies=@($copy)}
                CopyWindows=@(Get-SHIRCopyWindow @($copy) $cache -CPUWarning 55)
            }
            $r.CopyWindows[0].Signal | Should -BeExactly HighCPU
            foreach ($asTable in $true,$false) {
                $day = $r | ConvertTo-Json -Depth 10 | ConvertFrom-Json -AsHashtable:$asTable
                $w = $day.CopyWindows[0]
                (Format-SHIRTransferSection $day $true) -join '' | Should -Match 'VM signal</dt><dd>High CPU'
                $w.PeakCPU = 54
                (Format-SHIRTransferSection $day $true) -join '' | Should -Match 'VM signal</dt><dd>Unknown'
                $w.Signal | Should -BeExactly HighCPU
                $w.Signal = 'NoThresholdCrossed'
                (Format-SHIRTransferSection $day $true) -join '' | Should -Match 'Within thresholds'
                $w.PeakCPU = 99
                (Format-SHIRTransferSection $day $false) -join '' | Should -Not -Match 'Within thresholds'
                $w.Signal = 'HighCPU'
                $w.MinimumMB = 1023
                (Format-SHIRTransferSection $day $false) -join '' | Should -Match 'VM signal</dt><dd>Unknown'
                $w.Signal = 'CPUAndMemory'
                (Format-SHIRTransferSection $day $true) -join '' | Should -Match 'High CPU and low memory'
                $day.ComparisonProfile = 'malformed'
                (Format-SHIRTransferSection $day $true) -join '' | Should -Match 'VM signal</dt><dd>Unknown'
                $day.ComparisonProfile = $null
                (Format-SHIRTransferSection $day $true) -join '' | Should -Match 'High CPU and low memory'
            }
        }

        It 'keeps readings just below CPU and memory thresholds distinct from the thresholds in HTML' {
            $start = [datetime]::UnixEpoch
            $copy = @{RunId='one'; Activity='Send'; Pipeline='daily'; StartUtc=$start; EndUtc=$start.AddMinutes(1)}
            $cache = @{'Percentage CPU'=@{$start=84.999}; 'Available Memory Bytes'=@{$start=1GB}}
            $window = Get-SHIRCopyWindow @($copy) $cache
            $html = (Format-SHIRCopyDetail $copy $window 85) -join ''
            $html | Should -Match '84\.999%.*Within thresholds'
            $cache.'Available Memory Bytes'[$start] = 1023.999MB
            $window = Get-SHIRCopyWindow @($copy) $cache
            (Format-SHIRCopyDetail $copy $window 85) -join '' | Should -Match '1023\.999 MiB.*Low memory'
        }

        It 'withholds a standalone queue approval and transfer history when the detail contradicts its completeness flag' {
            $end = [datetime]::new(2026, 1, 15, 0, 0, 0, [DateTimeKind]::Utc)
            $days = foreach ($i in 0..7) {
                $copies = @(
                    @{RunId='a';Status='Succeeded';Bytes=8MB;Seconds=1;QueueSeconds=1}
                    @{RunId='b';Status='Succeeded';Bytes=1MB;Seconds=8;QueueSeconds=11}
                )
                @{
                    Runtime='ir'; Target='sub/rg/f'; Hours=24; EndUtc=$end.AddDays(-$i)
                    Assessment=@{Summary=@()}; Gaps=@()
                    Pipeline=@{
                        WindowBasis='LastUpdated'; FactoryRuns=2; FactorySucceeded=2; FactoryFailures=0
                        FactoryInProgress=0; FactoryCancelled=0; SuccessPercent=100
                        RunsSelected=2; RunsInspected=2; RunsNotSelected=0; RunsFailedToInspect=0
                        MaxRuns=2; Incomplete=$false; SuccessfulCopies=2; FailedCopies=0
                        CopiesWithBytes=2; TimedCopies=2; SuccessfulCopyBytes=9MB; WeightedBytesPerSecond=1MB
                        ObservedRuns=@(@{RunId='a';Status='Succeeded'},@{RunId='b';Status='Succeeded'})
                        Copies=$copies
                    }
                }
            }
            $today = $days[0]
            $prior = $days[1..7]
            $policy = @{thresholds=@{maximumQueueSeconds=10}}
            (Test-SHIRPolicy $prior[0] $policy).State | Should -Be Breach
            (Get-SHIRTrend $today $prior | Where-Object Name -EQ WeightedBytesPerSecond).State | Should -Be Stable
            $p = $prior[0].Pipeline
            $p.MaxRuns = 1
            (Get-SHIRHistoryPipeline $prior[0]).Incomplete | Should -BeTrue
            $p.Copies = @($p.Copies[0])
            $p.MaxRuns = $p.RunsSelected = $p.RunsInspected = $p.RunsNotSelected = 1
            $p.SuccessfulCopies = $p.CopiesWithBytes = $p.TimedCopies = 1
            $p.SuccessfulCopyBytes = $p.WeightedBytesPerSecond = 8MB
            (Test-SHIRPolicy $prior[0] $policy).State | Should -Be Unknown
            $rate = Get-SHIRTrend $today $prior | Where-Object Name -EQ WeightedBytesPerSecond
            $rate.Days | Should -Be 6
            $rate.State | Should -Be Unknown
            $board = Get-SHIRDashboard $today $prior 7
            $board.Rows[-2].Rate | Should -BeNullOrEmpty
            $board.Rows[-2].GiB | Should -BeNullOrEmpty
            $board.Rows[-2].Success | Should -Be 100
            (Get-SHIROutlook $today $prior 85 10)[2].State | Should -Be InsufficientEvidence
            $p.Incomplete | Should -BeFalse
            $p.Copies[0].QueueSeconds = 11
            (Test-SHIRPolicy $prior[0] $policy).State | Should -Be Breach
        }
    }
}

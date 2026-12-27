Describe 'Historical evidence across module upgrades' {
    InModuleScope SHIRDoctor {
        BeforeEach {
            $end = [datetime]::new(2026, 7, 2, 0, 0, 0, [DateTimeKind]::Utc)
            $days = foreach ($age in 0..7) {
                $runs = foreach ($id in 'fast', 'slow') {
                    [pscustomobject]@{RunId = $id; Pipeline = 'p'; Status = 'Succeeded'}
                }
                $copies = foreach ($run in $runs) {
                    $copyRate = if ($run.RunId -eq 'fast') { 1000 } else { 10 }
                    [pscustomobject]@{RunId = $run.RunId; Pipeline = 'p'; Status = 'Succeeded'; Activity = 'copy'
                        Role = 'Delivery'; Seconds = 60; KBps = $copyRate; Bytes = 60KB * $copyRate}
                }
                [pscustomobject]@{
                    Hours = 24; EndUtc = $end.AddDays(-$age); StartUtc = $end.AddDays(-$age - 1)
                    Complete = $true; Target = 's/rg/f'; Runtime = 'ir'
                    Requested = @{Pipeline = $true; Capacity = $true}
                    ComparisonProfile = '[85,85,10,0,0,"rg","host","",["a:10"]]'
                    Capacity = @{State = $(if ($age -in 1, 2) { 'SustainedPressure' } else { 'NoSustainedPressure' })}
                    Assessment = @{Summary = @([pscustomobject]@{Name = 'QueueLength'; Verified = $true
                        Samples = 1440; Definition = 'minute-v1'; Mean = 1; Max = (993 - 7 * $age) / 100.0})}
                    VMName = 'host'; VMResourceGroup = 'rg'; VM = @{CPUSamples = 1440; AverageCPU = 40; PeakCPU = 50}
                    Pipeline = @{
                        WindowBasis = 'LastUpdated'; Incomplete = $false; ObservedRuns = $runs; Copies = $copies
                        FactoryRuns = 2; FactorySucceeded = 2; FactoryFailures = 0; FactoryCancelled = 0; FactoryInProgress = 0
                        SuccessPercent = 100; SuccessfulCopies = 2; FailedCopies = 0; SuccessfulCopyBytes = 60600KB
                        CopiesWithBytes = 2; WeightedBytesPerSecond = 517120
                    }
                }
            }
            $today = $days[0]
            $history = $days[1..7] | ConvertTo-Json -Depth 10 | ConvertFrom-Json
        }

        It 'withholds duplicate-counted 2.35.0 transfers and retains independent measurements' {
            $clean = Get-SHIRTrend $today $history | Where-Object Name -EQ WeightedBytesPerSecond
            $clean.State | Should -Be Stable
            $clean.Baseline | Should -Be 517120
            foreach ($day in $history) {
                # A repeated fast run inflated the old mean by counting its copy twice.
                $p = $day.Pipeline
                $p.ObservedRuns += $p.ObservedRuns[0]
                $p.Copies += $p.Copies[0]
                $p.FactoryRuns = $p.FactorySucceeded = $p.SuccessfulCopies = $p.CopiesWithBytes = 3
                $p.SuccessfulCopyBytes = 120600KB
                $p.WeightedBytesPerSecond = 686080
            }
            $kept = @(Add-SHIRHistoryEvidence $today $history 7 85 10)
            $kept.Count | Should -Be 7
            $rate = $today.Trends | Where-Object Name -EQ WeightedBytesPerSecond
            $rate.State | Should -Be Unknown
            $rate.Days | Should -Be 0
            (Get-SHIRTrend $today $history | Where-Object Name -EQ FactoryFailures).Days | Should -Be 0
            @(Get-SHIRFinding $today).RuleId | Should -Not -Contain ADF002
            $today.TransferAnomalies | Should -BeNullOrEmpty
            $today.Outlook.Days | Should -Be @(8, 8, 1)
            $dashboard = Get-SHIRDashboard $today $kept 7
            $dashboard.Rows[-2].CPU | Should -Be 40
            foreach ($key in 'Success', 'GiB', 'Rate') {
                $dashboard.Rows[-2].$key | Should -BeNullOrEmpty
                $dashboard.Rows[-1].$key | Should -Not -BeNullOrEmpty
            }
            $history[0].Pipeline.Copies.Count | Should -Be 3
        }

        It 'preserves case-only identifiers and excludes actual setting changes' {
            $today.Target = 's/RG/f'
            $today.ComparisonProfile = '[85,85,10,0,0,"RG","HOST","",["A:10"]]'
            $kept = @(Add-SHIRHistoryEvidence $today $history 7 85 10)
            $kept.Count | Should -Be 7
            (Get-SHIRPlan $today $kept).State | Should -Be RecurringPressure
            ($today.Trends | Where-Object Name -EQ VMMeanCPU).Days | Should -Be 7
            $today.Outlook.Days | Should -Be @(8, 8, 8)
            $history[0].ComparisonProfile = $history[0].ComparisonProfile.Replace('a:10', 'a:11')
            $history[1].ComparisonProfile = $history[1].ComparisonProfile.Replace('host', 'other')
            (Get-SHIRPlan $today $history).VerifiedWindows | Should -Be 6
            (Get-SHIRTrend $today $history | Where-Object Name -EQ VMMeanCPU).Days | Should -Be 5
        }

        It 'uses the inclusive transfer and fitted queue boundaries for <rate> KB/s and peak <peak>' -ForEach @(
            @{rate = 0.800001; peak = 9.92999; flags = 0; state = 'Estimate'}
            @{rate = 0.8;      peak = 9.93;    flags = 1; state = 'Review'}
            @{rate = 0.799999; peak = 9.93001; flags = 1; state = 'Review'}
        ) {
            foreach ($day in $history) { foreach ($copy in $day.Pipeline.Copies) { $copy.KBps = 1 } }
            foreach ($copy in $today.Pipeline.Copies) { $copy.KBps = $rate }
            $today.Assessment.Summary[0].Max = $peak
            # Seven prior peaks 9.44, 9.51, ..., 9.86 and 9.93 predict exactly 10.
            (Get-SHIROutlook $today $history 85 10)[1].State | Should -Be $state
            @(Get-SHIRTransferAnomaly $today $history | Where-Object Metric -EQ KBps).Count | Should -Be $flags
        }
    }
}

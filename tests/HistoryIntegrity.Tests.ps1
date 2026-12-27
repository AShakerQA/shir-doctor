Describe 'Daily comparisons with incomplete or changing evidence' {
    InModuleScope SHIRDoctor {
        BeforeEach {
            $end = [datetime]::new(2026, 7, 2, 0, 0, 0, [DateTimeKind]::Utc)
            $days = 0..7 | ForEach-Object {
                [pscustomobject]@{
                    Hours = 24
                    EndUtc = $end.AddDays(-$_)
                    Runtime = 'ir'
                    Target = 's/rg/f'
                    Complete = $true
                    ComparisonProfile = '[85,85,10,0,0,"rg","vm","",["a:10"]]'
                    Capacity = @{State = 'NoSustainedPressure'}
                    VMName = 'vm'
                    VMResourceGroup = 'rg'
                    VM = @{CPUSamples = 1440; AverageCPU = 30; PeakCPU = 40}
                    Pipeline = @{WindowBasis = 'LastUpdated'; Incomplete = $false; WeightedBytesPerSecond = 100000}
                    Assessment = @{Summary = @()}
                }
            }
            $today = $days[0]
            $history = $days[1..7]
        }

        It 'compares the unrounded rate against the threshold for <rate> B/s' -ForEach @(
            @{rate = 80004; expected = 'Stable'}
            @{rate = 80000; expected = 'Regression'}
            @{rate = 79996; expected = 'Regression'}
        ) {
            $today.Pipeline.WeightedBytesPerSecond = $rate
            $trend = Get-SHIRTrend $today $history | Where-Object Name -EQ WeightedBytesPerSecond
            $trend.ChangePercent | Should -Be -20
            $trend.State | Should -Be $expected
            $rules = @(Get-SHIRFinding @{Trends = @($trend)})
            ($rules.RuleId -contains 'ADF002') | Should -Be ($expected -eq 'Regression')
        }

        It 'does not lose an exact 20 percent change to binary averaging error' {
            foreach ($old in $history) {
                $old.VM.AverageCPU = 78.1
                $old.VM.PeakCPU = 80
                $old.Pipeline.WeightedBytesPerSecond = 32.7
            }
            $today.VM.AverageCPU = 93.72
            $today.VM.PeakCPU = 95
            $today.Pipeline.WeightedBytesPerSecond = 26.16
            $trend = Get-SHIRTrend $today $history
            ($trend | Where-Object Name -EQ VMMeanCPU).State | Should -Be Regression
            ($trend | Where-Object Name -EQ WeightedBytesPerSecond).State | Should -Be Regression
            $today.VM.AverageCPU = 93.719999
            $today.Pipeline.WeightedBytesPerSecond = 26.160001
            $trend = Get-SHIRTrend $today $history
            ($trend | Where-Object Name -EQ VMMeanCPU).State | Should -Be Stable
            ($trend | Where-Object Name -EQ WeightedBytesPerSecond).State | Should -Be Stable
        }

        It 'rejects invalid VM readings per signal across dashboard, forecast and trend' {
            $today.VM.AverageCPU = 50
            $today.VM.PeakCPU = 60
            $history[0].VM.CPUSamples = 1439
            $history[0].VM.CollectionErrors = @(@{Metric = 'Percentage CPU'; Code = 'InvalidSamples'})
            $history[0].Complete = $false
            $history[1].VM.CPUSamples = 1441
            $trend = Get-SHIRTrend $today $history | Where-Object Name -EQ VMMeanCPU
            $trend.Days | Should -Be 5
            $trend.State | Should -Be Unknown
            (Get-SHIROutlook $today $history 85 10)[0].Days | Should -Be 6
            $board = Get-SHIRDashboard $today $history 7
            ($board.Changes | Where-Object Metric -EQ CPU).Day | Should -BeNullOrEmpty
            ($board.Changes | Where-Object Metric -EQ CPU).Week | Should -Be 20
            ($board.Changes | Where-Object Metric -EQ Rate).Day | Should -Be 0
            $today.VM.CollectionErrors = $history[0].VM.CollectionErrors
            ((Get-SHIRDashboard $today $history 7).Changes | Where-Object Metric -EQ CPU).Week | Should -BeNullOrEmpty
        }

        It 'requires comparable planning windows even when called outside the daily report' {
            foreach ($i in 0, 1) { $history[$i].Capacity.State = 'SustainedPressure' }
            (Get-SHIRPlan $today $history).State | Should -Be RecurringPressure
            $history[0].ComparisonProfile = $today.ComparisonProfile.Replace('[85', '[50')
            $history[1].ComparisonProfile = $null
            $plan = Get-SHIRPlan $today $history
            $plan.VerifiedWindows | Should -Be 6
            $plan.PressureDays | Should -Be 0
            $plan.State | Should -Be InsufficientEvidence
        }

        It 'keeps UTC cutoffs stable in differing timestamp representations' {
            $history[0].EndUtc = [datetime]::SpecifyKind($end.AddDays(-1), 'Unspecified')
            $history[1].EndUtc = '2026-06-30T05:30:00+05:30'
            (Get-SHIRPlan $today $history).VerifiedWindows | Should -Be 8
            (Get-SHIRTrend $today $history)[0].Days | Should -Be 7
            (Get-SHIRDashboard $today $history 7).Rows[-2].Available | Should -BeTrue
            $history[0].EndUtc = 'invalid'
            (Get-SHIROutlook $today $history 85 10)[0].Days | Should -Be 7
            (Get-SHIRPlan $today $history).VerifiedWindows | Should -Be 7
            (Get-SHIRTrend $today $history)[0].Days | Should -Be 6
            (Get-SHIRDashboard $today $history 7).Rows[-2].Available | Should -BeFalse
        }

        It 'compares alert counts only with known identical discovery scopes' {
            Mock Invoke-SHIRRead {
                if ($Command -eq 'Get-AzMetricAlertRuleV2' -and !$Arguments.ResourceGroupName) {
                    @{Enabled = $true; Scopes = @('/subscriptions/s/resourceGroups/rg/providers/Microsoft.DataFactory/factories/f')
                      Criteria = @{MetricName = 'IntegrationRuntimeQueueLength'}; ActionGroupId = 'demo'}
                }
            }
            $ctx = @{Subscription = @{Id = 's'}}
            $report = @{Target = 's/rg/f'}
            $previous = @{Audit = @(Get-SHIRAudit $report $ctx); VMName = 'before'}
            $current = @{Audit = @(Get-SHIRAudit $report $ctx -FactoryGroupAlertsOnly); VMName = 'after'}
            $previous = $previous | ConvertTo-Json -Depth 5 | ConvertFrom-Json
            $row = $previous.Audit | Where-Object Check -EQ 'Alert/QueueLength'
            $row.State | Should -Be Observed
            ($current.Audit | Where-Object Check -EQ 'Alert/QueueLength').State | Should -Be Review
            @(Get-SHIRDrift $current $previous).Setting | Should -Be @('MappedVM')
            $row.DiscoveryScope = 'FactoryGroup'
            (Get-SHIRDrift $current $previous).Setting | Should -Contain 'Audit/Alert/QueueLength'
            $row.PSObject.Properties.Remove('DiscoveryScope')
            @(Get-SHIRDrift $current $previous).Setting | Should -Be @('MappedVM')
        }
    }
}

Describe 'Factory warning precision' {
    It 'withholds ambiguous rounded-only and invalid status results' {
        $p = @{FactoryFailures = 50; SuccessPercent = 95.0}
        @(Get-SHIRFinding @{Pipeline = $p}).RuleId | Should -Not -Contain ADF001
        $p.FactorySucceeded = 950
        $p.InspectionErrors = @{InvalidRunStatus = 1}
        @(Get-SHIRFinding @{Pipeline = $p}).RuleId | Should -Not -Contain ADF001
    }

    It 'uses finished counts before rounding for <failed> failures among <total> completed runs' -ForEach @(
        @{failed = 50; total = 1001; expected = $false}
        @{failed = 50; total = 1000; expected = $true}
        @{failed = 51; total = 1019; expected = $true}
    ) {
        $p = @{FactoryFailures = $failed; FactorySucceeded = $total - $failed; SuccessPercent = 95.0}
        $rules = @(Get-SHIRFinding @{Pipeline = $p})
        ($rules.RuleId -contains 'ADF001') | Should -Be $expected
    }
}

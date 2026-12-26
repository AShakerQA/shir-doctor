Describe 'Attention required' {
    InModuleScope SHIRDoctor {
        It 'condenses overlapping telemetry alerts and keeps the original evidence' {
            $report = @{
                Nodes = @([pscustomobject]@{Status='Online'})
                VM = @{PeakCPU=18.89}
                Complete = $false
                Gaps = @('AvailableMemory validity', 'AvailableMemory')
                Assessment = @{
                    Missing = @('AvailableMemory validity', 'AvailableMemory')
                    Warnings = @('Available memory is zero or negative; verify runtime telemetry')
                    Cautions = @('Constant runtime CPU. Compare with VM telemetry.', 'Constant runtime CPU exceeds the observed VM peak.')
                    Summary = @(
                        [pscustomobject]@{Name='CpuPercentage'; Min=50; Max=50; Samples=1440}
                        [pscustomobject]@{Name='AvailableMemory'; Invalid=1440}
                    )
                }
            }
            $report.Findings = @(Get-SHIRFinding $report)
            $before = $report | ConvertTo-Json -Depth 10
            $html = (Format-SHIRAttention $report $false) -join ''
            $visible, $details = $html -split '<details>'
            ([regex]::Matches($visible, "class='finding'")).Count | Should -Be 2
            $visible | Should -Match 'Flat runtime CPU and rejected memory'
            $visible | Should -Match 'One online node'
            $visible | Should -Not -Match 'Incomplete evidence|DATA001'
            foreach ($code in 'SHIR001', 'SHIR002', 'SHIR003', 'SHIR004', 'DATA001') {
                ([regex]::Matches($details, $code)).Count | Should -Be 1
            }
            $details | Should -Match '50% vs VM peak 18.89%'
            $details | Should -Match '1,?440 rejected memory samples'
            $details | Should -Match 'AvailableMemory validity, AvailableMemory'
            ((Format-SHIRAttention $report $true) -join '') | Should -Be ($html.Replace('<details>', '<details open>'))
            ($report | ConvertTo-Json -Depth 10) | Should -BeExactly $before
        }

        It 'keeps other gaps and critical observations visible with the highest severity first' {
            $report = @{
                Gaps = @('AvailableMemory', 'VM')
                Assessment = @{
                    Warnings = @('Queue threshold reached', 'Queue threshold reached')
                    Critical = @('VM not running')
                    Summary = @([pscustomobject]@{Name='AvailableMemory'; Invalid=1})
                }
            }
            $report.Findings = @(Get-SHIRFinding $report)
            $items = @(Get-SHIRReviewItem $report $report.Gaps)
            $items.Count | Should -Be 4
            $items[0].Level | Should -Be Critical
            $items[0].Title | Should -Be 'VM not running'
            $items.Title | Should -Contain 'Incomplete: VM'
            $items.Title | Should -Contain 'Queue threshold reached'
            $items.Title | Should -Contain 'Rejected runtime memory readings'
        }

        It 'merges CPU threshold alerts only when queued CPU pressure is sustained' {
            $cpu = [pscustomobject]@{Metric='CpuPercentage'; LongestQueuedPressureMinutes=6}
            $report = @{
                Assessment = @{Warnings=@('CPU threshold reached')}
                Capacity = @{State='SustainedPressure'; SustainedMinutes=5; Pressure=@($cpu)}
            }
            $report.Findings = @(Get-SHIRFinding $report)
            $items = @(Get-SHIRReviewItem $report)
            $items.Count | Should -Be 1
            $items[0].Title | Should -Match '6 consecutive minutes'
            $cpu.LongestQueuedPressureMinutes = 4
            @(Get-SHIRReviewItem $report).Count | Should -Be 2
        }

        It 'does not hide factory failures, policy breaches or missed objectives under healthy runtime status' {
            $report = @{
                Assessment = @{Health='Healthy'}
                PolicyResults = @([pscustomobject]@{State='Breach'})
                Pipeline = @{FactoryFailures=1; SuccessPercent=99}
                ServiceLevels = @([pscustomobject]@{State='Late'})
                Reliability = @([pscustomobject]@{State='Missed'})
                Recovery = @{Recovered=1}
            }
            $report.Findings = @(Get-SHIRFinding $report)
            $items = @(Get-SHIRReviewItem $report)
            $items.Count | Should -Be 4
            $items.Title | Should -Contain 'Monitoring policy breached'
            $items.Title | Should -Contain 'Failed factory runs'
            $report.Pipeline.SuccessPercent = 90
            $report.Findings = @(Get-SHIRFinding $report)
            @(Get-SHIRReviewItem $report).Count | Should -Be 4
        }

        It 'escapes labels, ranks duplicate observations, and keeps unrelated gaps' {
            $report = @{
                Assessment = @{Missing=@('Guest Disk','<b>')}
                Findings = @(
                    @{RuleId='<img>'; Severity='Advisory'; Title='<same>'; Recommendation='one'}
                    @{RuleId='rule'; Severity='Critical'; Title='<same>'; Recommendation='<two>'}
                    @{RuleId='other'; Severity='<bad>'; Title='<other>'; Recommendation='three'}
                )
            }
            $html = (Format-SHIRAttention $report $false) -join ''
            $html | Should -Not -Match '<img>|<b>|<same>|<two>|<other>|<bad>'
            $html | Should -Match '&lt;img&gt;'
            $html | Should -Match 'Incomplete: Guest Disk, &lt;b&gt;'
            $html | Should -Match '&lt;two&gt;'
            $html | Should -Not -Match '>one<'
        }

        It 'supports legacy health reports and suppresses empty sections' {
            Format-SHIRAttention @{Assessment=@{Health='Healthy'}} $false | Should -BeNullOrEmpty
            $legacy = @{Assessment=@{Cautions=@('Constant runtime CPU. Compare with VM telemetry.')}}
            (Format-SHIRAttention $legacy $false) -join '' | Should -Match 'Flat runtime CPU'
            $legacy.Assessment.Cautions += 'Constant runtime CPU exceeds the observed VM peak.'
            (Format-SHIRAttention $legacy $false) -join '' | Should -Match 'above the VM peak'
        }
    }
}

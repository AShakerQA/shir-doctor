Describe 'Transfer report presentation' {
    InModuleScope SHIRDoctor {
        It 'combines classified stages once and keeps measurements separate from totals' {
            $report = @{
                Pipeline = @{
                    FactoryRuns = 1
                    FactoryCancelled = 0
                    FactoryInProgress = 0
                    P95RunSeconds = 31.456
                    SuccessfulCopies = 2
                    CopiesWithBytes = 2
                    SuccessfulCopyBytes = 2000000
                    WeightedBytesPerSecond = 500000
                    P95CopySeconds = 4
                    P95QueueSeconds = 0
                    RoleTotals = @(
                        [pscustomobject]@{Role='Delivery'; Copies=1; WithBytes=1; Bytes=1000000}
                        [pscustomobject]@{Role='Archive'; Copies=1; WithBytes=1; Bytes=1000000}
                    )
                }
                Contention = @{Peak=1; Skipped=0}
            }
            $html = (Format-SHIRTransferSection $report $false) -join ''
            ([regex]::Matches($html, '<table ')).Count | Should -Be 1
            $html | Should -Match 'Delivery.*1.00 MB.*Archive.*1.00 MB.*All stages.*2.00 MB'
            $html | Should -Match '500.00 KB/s'
            $html | Should -Match 'P95 queue 0 s'
            $html | Should -Match '31.46 s'
            $html | Should -Not -Match 'Observed copy overlap|Retry and recovery|Unclassified'
            (Format-SHIRTransferSection $report $true) -join '' | Should -Match 'Observed copy overlap'
        }

        It 'preserves distinct attempts and their corresponding VM evidence for the same activity' {
            $start = [datetime]'2026-01-02T03:04:05Z'
            $common = @{Pipeline='one'; RunId='r'; Activity='copy'; Role='Delivery'; QueueSeconds=0; KBps=42}
            $report = @{
                Pipeline = @{
                    FailedCopies = 1
                    ObservedRuns = @(@{
                        Pipeline='one'; RunId='r'; Status='Succeeded'; Start=[datetimeoffset]'2026-01-02T04:04:02+01:00'; End=$start.AddSeconds(11)
                    })
                    Copies = @(
                        $common + @{Status='Failed'; RetryAttempt=0; FailureType='UserError'; Bytes=0}
                        $common + @{Status='Succeeded'; RetryAttempt=1; FilesWritten=1; Seconds=8; Bytes=1000}
                    )
                    Journeys = @(@{Pipeline='one';RunId='r';State='Ambiguous'})
                    RunBreakdowns = @(@{
                        Pipeline='one'; RunId='r'; CoveredSeconds=11; UnobservedSeconds=3; Untimed=1
                        Intervals=@(@{Name='lookup'; Status='Succeeded'; StartUtc=$start; EndUtc=$start.AddSeconds(11); Seconds=11})
                    })
                }
                CopyWindows = @(
                    $common + @{Matched=1; Minutes=1; PeakCPU=24; MinimumMB=200; Signal='LowMemory'}
                    $common + @{Matched=1; Minutes=2; PeakCPU=7; MinimumMB=400; Signal='Unknown'}
                )
                Recovery = @{RetryObservations=@($common); RunsWithoutGroup=1}
            }
            $before = ConvertTo-Json $report -Depth 8
            $html = (Format-SHIRTransferSection $report $false) -join ''
            $html | Should -Match 'Run 1 / one / Succeeded / 2026-01-02 03:04:02 UTC'
            $html | Should -Match 'Ambiguous.*UserError.*0 B.*24%.*200 MiB.*Low memory.*Retry 1.*1.00 KB.*7%.*400 MiB'
            $html | Should -Match '11 s covered.*3 s unobserved.*1 untimed.*lookup.*2026-01-02 03:04:05'
            $html | Should -Match 'Explicit retries.*1'
            $html | Should -Not -Match '<details open'
            (Format-SHIRTransferSection $report $true) -join '' | Should -Not -Match '<details>'
            ConvertTo-Json $report -Depth 8 | Should -BeExactly $before
            $report.CopyWindows[0].RunId = 'another'
            $invalid = (Format-SHIRTransferSection $report $false) -join ''
            $invalid | Should -Match 'could not be matched'
            $invalid | Should -Not -Match '24%'
            $report.CopyWindows = @($report.CopyWindows[1])
            (Format-SHIRTransferSection $report $false) -join '' | Should -Not -Match 'Paired VM minutes|7%'
        }

        It 'renders only known VM signal labels and keeps thresholds distinct from missing evidence' {
            $report = @{
                Pipeline = @{Copies=@(1..4 | ForEach-Object { @{RunId='r'; Pipeline='one'; Activity="copy$_"} })}
                CopyWindows = @(
                    @{RunId='r'; Pipeline='one'; Activity='copy1'; Signal='HighCPU'}
                    @{RunId='r'; Pipeline='one'; Activity='copy2'; Signal='CPUAndMemory'}
                    @{RunId='r'; Pipeline='one'; Activity='copy3'; Signal='NoThresholdCrossed'}
                    @{RunId='r'; Pipeline='one'; Activity='copy4'; Signal='<svg onload=bad>'}
                )
            }
            $html = (Format-SHIRTransferSection $report $false) -join ''
            $html | Should -Match 'High CPU.*High CPU and low memory.*Within thresholds.*Unknown'
            $html | Should -Not -Match 'onload|<svg'
        }

        It 'keeps an unclassified stage distinct from delivery and flags incomplete inspection' {
            $report = @{Pipeline=@{
                Incomplete=$true; RunsInspected=1; RunsFailedToInspect=1; RunsNotSelected=7
                InspectionErrors=@{AccessDenied=1}
                RoleTotals=@([pscustomobject]@{Role='Unclassified'; Copies=2; WithBytes=1; Bytes=0})
            }}
            $html = (Format-SHIRTransferSection $report $false) -join ''
            $html | Should -Match 'Partial activity data.*1 inaccessible.*7 outside.*AccessDenied'
            $html | Should -Match 'Unclassified.*0 B.*Map activity roles'
            $html | Should -Not -Match 'All stages|<td>Delivery|<td>Archive'
        }

        It 'distinguishes zero updates from missing factory data' {
            $report = @{Requested=@{Pipeline=$true}}
            (Format-SHIRTransferSection $report $false) -join '' | Should -Match 'unavailable'
            $report.Pipeline = @{FactoryRuns=0; SuccessfulCopies=0; Copies=@()}
            $html = (Format-SHIRTransferSection $report $false) -join ''
            $html | Should -Match 'No factory runs updated'
            $html | Should -Not -Match 'unavailable|Successful transfers|<table|<details'
        }

        It 'retains factory failure hints and rerun evidence when individual attempts are unavailable' {
            $report = @{
                Pipeline = @{
                    FailedCopies=1
                    Copies=@(@{RunId='r'; Pipeline='daily'; Status='Failed'})
                    FailureDiagnostics=@(@{
                        Category='Connectivity'; NextCheck='Check endpoint <target>'; Occurrences=1
                    })
                }
                Recovery = @{
                    Groups=@(@{Pipeline='daily'; LastRun='r'; ObservedRuns=2; State='StillFailed'; SpanSeconds=51})
                    CopiesWithoutAttempt=1
                }
            }
            $html = (Format-SHIRTransferSection $report $false) -join ''
            $html | Should -Match 'Failed copies.*Connectivity.*Check endpoint &lt;target&gt;'
            $html | Should -Match 'Copy activity / Failed.*StillFailed.*51.*Copies without attempt metadata.*1'
            $html | Should -Not -Match 'Explicit retries|<target>|Successful transfers'
        }

        It 'keeps a large list folded and encodes run identifiers, retry labels and stage outcomes' {
            $label = "'><img src=x>"
            $report = @{Pipeline=@{
                Copies = @(foreach ($id in 1..6) { @{RunId="$label$id"; Pipeline=$label; Activity=$label; RetryAttempt=$label} })
                Journeys = @(@{RunId="${label}1"; Pipeline=$label; State=$label})
            }}
            $html = (Format-SHIRTransferSection $report $false) -join ''
            $html | Should -Match 'Inspected runs \(6\)'
            $html | Should -Match '&lt;img'
            $html | Should -Not -Match '<img'
            ([regex]::Matches($html,'<details>')).Count | Should -Be 7
            ([regex]::Matches($html,'</details>')).Count | Should -Be 7
        }
    }
}

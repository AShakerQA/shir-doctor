Describe 'Observed copy execution timeline' {
    InModuleScope SHIRDoctor {
        BeforeEach {
            $start = [datetime]::new(2026, 1, 15, 0, 0, 0, [DateTimeKind]::Utc)
            $send = @{
                RunId='r1'; Pipeline='Batch'; Activity='Send'; Role='Delivery'; Status='Succeeded'
                StartUtc=$start; EndUtc=$start.AddMinutes(1); Seconds=38; QueueSeconds=0; KBps=2.5
            }
            $retain = @{
                RunId='r2'; Pipeline='Batch'; Activity='Retain'; Role='Archive'; Status='Failed'
                StartUtc=$start.AddSeconds(30); EndUtc=$start.AddSeconds(90); RetryAttempt=2
            }
        }

        It 'aligns overlaps in chronological order and keeps independently measured durations out of the bars' {
            $pipeline = @{Copies=@($retain, $send)}
            $before = $pipeline | ConvertTo-Json -Depth 6
            $saved = [cultureinfo]::CurrentCulture
            try {
                [cultureinfo]::CurrentCulture = [cultureinfo]'de-DE'
                $html = (Format-SHIRCopyTimeline $pipeline $null $false) -join ''
            }
            finally { [cultureinfo]::CurrentCulture = $saved }
            $html | Should -Match '<details><summary>Copy execution timeline</summary>'
            $html | Should -Match 'Delivery.*Send.*Elapsed 60 s.*left:0%;width:66\.66.*Copy 38 s.*Queue 0 s'
            $html | Should -Match 'Archive.*Retain.*Retry 2.*Failed.*left:33\.33.*width:66\.66'
            ([regex]::Matches($html,'>Overlaps<')).Count | Should -Be 2
            ([regex]::Matches($html,"aria-hidden='true'")).Count | Should -Be 2
            $html | Should -Not -Match 'VM data|Peak CPU|Min available memory|Copy 0 s'
            ($pipeline | ConvertTo-Json -Depth 6) | Should -BeExactly $before
        }

        It 'handles offsets across midnight and does not mark touching intervals as overlapping' {
            $send.StartUtc = '2026-01-15T00:59:59.500+01:00'
            $send.EndUtc = [datetimeoffset]'2026-01-15T01:00:00+01:00'
            $retain.StartUtc = [datetime]::SpecifyKind($start, [DateTimeKind]::Unspecified)
            $html = (Format-SHIRCopyTimeline @{Copies=@($send,$retain)} $null $true) -join ''
            $html | Should -Match '<details open>'
            $html | Should -Match '14 Jan 2026 23:59:59\.5 UTC.*to 15 Jan 2026 00:01:30 UTC'
            $html | Should -Match '14 Jan 2026 23:59:59\.5 &ndash; 15 Jan 2026 00:00:00 UTC.*Elapsed 0\.5 s'
            $html | Should -Not -Match 'Overlaps'
        }

        It 'starts a new scale only after five idle minutes from the furthest end' {
            $send.EndUtc = $start.AddMinutes(4)
            $third = @{StartUtc=$start.AddMinutes(9); EndUtc=$start.AddMinutes(10); Role='Staging'}
            $last = @{StartUtc=$start.AddMinutes(15).AddSeconds(1); EndUtc=$start.AddMinutes(16); Role='Backup'}
            $html = (Format-SHIRCopyTimeline @{Copies=@($send,$retain,$third,$last)} $null $false) -join ''
            ([regex]::Matches($html,'class="copy-group"')).Count | Should -Be 2
            $html | Should -Match 'left:90%;width:10%.*Backup.*left:0%;width:100%'
        }

        It 'pairs VM context by original copy index and identifies incomplete minute coverage' {
            $pipeline = @{Copies=@($retain,$send)}
            $cache = @{'Percentage CPU'=@{$start=0}; 'Available Memory Bytes'=@{$start=1GB}}
            $windows = @(Get-SHIRCopyWindow $pipeline.Copies $cache)
            $html = (Format-SHIRCopyTimeline $pipeline $windows $true) -join ''
            $html | Should -Match 'Send.*1/1 paired min.*Peak CPU 0%.*1,?024 MiB.*Retain.*Partial VM data.*1/2 paired min'
            $windows[0].Activity = 'another'
            $html = (Format-SHIRCopyTimeline $pipeline $windows $true) -join ''
            $html | Should -Match 'Send.*Peak CPU 0%.*Retain.*VM data unavailable'
            $html = (Format-SHIRCopyTimeline $pipeline @($windows[1]) $true) -join ''
            $html | Should -Not -Match 'Peak CPU|MiB'
        }

        It 'requires matching UTC bounds for retries with otherwise identical observations' {
            $retry = $send.Clone()
            $retry.StartUtc = [datetime]::SpecifyKind($start.AddMinutes(1), [DateTimeKind]::Unspecified)
            $retry.EndUtc = '2026-01-15T01:02:00+01:00'
            $retry.RetryAttempt = 1
            $pipeline = @{Copies=@($send,$retry)}
            $next = $start.AddMinutes(1)
            $cache = @{'Percentage CPU'=@{$start=15; $next=75}; 'Available Memory Bytes'=@{$start=1GB; $next=2GB}}
            $windows = @(Get-SHIRCopyWindow $pipeline.Copies $cache)
            $windows[1].StartUtc.Kind | Should -Be Utc
            $windows[1].StartUtc | Should -Be $next
            $windows[1].EndUtc | Should -Be $start.AddMinutes(2)
            $valid = (Format-SHIRCopyTimeline $pipeline $windows $true) -join ''
            $valid | Should -Match 'Peak CPU 15%.*Retry 1.*Peak CPU 75%'
            $reversed = @($windows[1],$windows[0])
            (Format-SHIRCopyTimeline $pipeline $reversed $true) -join '' | Should -Not -Match 'Peak CPU|MiB'
            (Format-SHIRRunDetail $pipeline $reversed $true) -join '' | Should -Not -Match 'Peak VM CPU|MiB'
            $legacy = @($windows | Select-Object * -ExcludeProperty StartUtc,EndUtc)
            (Format-SHIRCopyTimeline $pipeline $legacy $true) -join '' | Should -Not -Match 'Peak CPU|MiB'
            (Format-SHIRRunDetail $pipeline $legacy $true) -join '' | Should -Match 'Peak VM CPU.*15%.*75%'
            $windows[1].EndUtc = $start.AddMinutes(2).AddTicks(-1)
            (Format-SHIRCopyTimeline $pipeline $windows $true) -join '' | Should -Not -Match 'Peak CPU 75%'
        }

        It 'suppresses missing, contradictory or invalid VM readings' {
            $pipeline = @{Copies=@($send)}
            $cache = @{'Percentage CPU'=@{$start=55}; 'Available Memory Bytes'=@{$start=2GB}}
            $windows = @(Get-SHIRCopyWindow $pipeline.Copies $cache)
            foreach ($field in 'Matched','Minutes','PeakCPU','MinimumMB','RunId','KBps','QueueSeconds') {
                $value = $windows[0].$field
                foreach ($bad in @($null, -1, 'untrusted')) {
                    $windows[0].$field = $bad
                    $html = (Format-SHIRCopyTimeline $pipeline $windows $true) -join ''
                    $html | Should -Match 'VM data unavailable'
                    $html | Should -Not -Match 'Peak CPU|MiB|untrusted'
                }
                $windows[0].$field = $value
            }
            $windows[0].PeakCPU = 500
            (Format-SHIRRunDetail $pipeline $windows $true) -join '' | Should -Not -Match 'Peak VM CPU|Within thresholds|500%'
            $windows[0].PeakCPU = 55
            $windows[0].Matched = 0
            (Format-SHIRRunDetail $pipeline $windows $true) -join '' | Should -Not -Match 'Within thresholds|Peak VM CPU'
            (Format-SHIRCopyTimeline $pipeline $windows $true) -join '' | Should -Not -Match 'Peak CPU'
        }

        It 'preserves minute precision and never converts missing paired readings to zero' {
            $send.StartUtc = '2026-01-15T00:00Z'
            $send.EndUtc = '2026-01-15 00:01:00Z'
            $cache = @{'Percentage CPU'=@{$start=55}; 'Available Memory Bytes'=@{$start=1GB}}
            (Get-SHIRCopyWindow @($send) $cache).Matched | Should -Be 1
            foreach ($bad in @($null, -1, [double]::NaN)) {
                $cache['Available Memory Bytes'][$start] = $bad
                $window = Get-SHIRCopyWindow @($send) $cache
                $window.Matched | Should -Be 0
                $window.Signal | Should -Be Unknown
                $window.MinimumMB | Should -BeNullOrEmpty
            }
        }

        It 'bounds the newest intervals, counts invalid times and ignores untrusted markup and invalid metrics' {
            $rows = @(foreach ($i in 26..1) {
                @{Activity="obs-$i!"; StartUtc=$start.AddSeconds($i); EndUtc=$start.AddSeconds($i + 1)}
            })
            $rows[0].Activity = "<img>$([char]0x202e)" + ('x' * 1000)
            $rows[0].Role = "Delivery' onclick='bad"
            $rows[0].Pipeline = '</summary><script>'
            $rows[0].Status = '<iframe>'
            $rows[0].QueueSeconds = [double]::NaN
            $rows[0].Seconds = 'invalid-seconds'
            $rows += @(@{StartUtc=$start;EndUtc=$start}, @{StartUtc='not a date';EndUtc=$start}, $null)
            $html = (Format-SHIRCopyTimeline @{Copies=$rows} $null $true) -join ''
            $html | Should -Match 'latest 24 of 26.*3 omitted'
            ([regex]::Matches($html,'<li>')).Count | Should -Be 24
            $html | Should -Match 'obs-3!.*obs-25!.*Unclassified.*&lt;img&gt;.*&lt;script&gt;.*&lt;iframe&gt;'
            $html | Should -Not -Match 'obs-[12]!|<script|<img|<iframe|onclick|\p{Cf}|x{90}|NaN|invalid-seconds'
        }

        It 'omits empty controls and refuses impossible or oversized observation sets' {
            Format-SHIRCopyTimeline @{Copies=@()} $null $false | Should -BeNullOrEmpty
            $invalid = @{Copies=@(@{StartUtc=$start;EndUtc=$start.AddSeconds(-1)}, @{Seconds=9})}
            $note = Format-SHIRCopyTimeline $invalid $null $false
            $note | Should -Match 'timeline unavailable.*2 copies'
            $note | Should -Not -Match '<details|copy-bar'
            Format-SHIRCopyTimeline @{Copies=(@($send) * 20001)} $null $true | Should -Match 'unavailable above 20,000'
        }

        It 'keeps the timeline local to full HTML on a JSON round trip' {
            $report = @{
                Pipeline=@{Copies=@($send);FactoryRuns=1;FactoryFailures=0;SuccessfulCopies=1}
                Assessment=@{Health='Healthy'}; Complete=$true; Runtime='test'; EndUtc=$start.AddHours(1)
            } | ConvertTo-Json -Depth 6 | ConvertFrom-Json
            Export-SHIRReport $report "$TestDrive/full.html" Html -View Detailed
            Export-SHIRReport $report "$TestDrive/safe.html" Html -RedactIdentifiers
            Export-SHIRReport $report "$TestDrive/mail.html" Email
            Get-Content "$TestDrive/full.html" -Raw | Should -Match '<details open><summary>Copy execution timeline'
            Get-Content "$TestDrive/safe.html" -Raw | Should -Not -Match 'copy-track|Batch|Send|Copy execution timeline'
            Get-Content "$TestDrive/mail.html" -Raw | Should -Not -Match 'copy-track|Copy execution timeline'
        }
    }
}

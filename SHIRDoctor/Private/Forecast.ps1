function Get-SHIROutlook($Report, $History, $CpuLimit, $QueueLimit) {
    $end = ([datetimeoffset]$Report.EndUtc).UtcDateTime
    $byDate = @{}
    foreach ($day in @($Report) + @($History)) { $byDate[([datetimeoffset]$day.EndUtc).UtcDateTime] = $day }
    foreach ($signal in 'VM peak CPU %', 'Peak queue', 'Writes GiB') {
        $limit = switch ($signal) { 'VM peak CPU %' { $CpuLimit } 'Peak queue' { $QueueLimit } }
        $y = @(foreach ($i in 7..0) {
                $day = $byDate[$end.AddDays(-$i)]
                if (!$day) { continue }
                switch ($signal) {
                    'VM peak CPU %' {
                        if ($day.VM.CPUSamples -ge (Get-SHIRMinimumSampleCount 24) -and $day.VM.CollectionErrors.Metric -notcontains 'Percentage CPU' -and $null -ne $day.VM.PeakCPU) { $day.VM.PeakCPU }
                    }
                    'Peak queue' {
                        $q = $day.Assessment.Summary | Where-Object Name -EQ QueueLength
                        if ($q.Verified -and $q.Samples -ge (Get-SHIRMinimumSampleCount 24) -and $null -ne $q.Max) { $q.Max }
                    }
                    'Writes GiB' {
                        $p = $day.Pipeline
                        if ($p -and !$p.Incomplete -and $p.CopiesWithBytes -eq $p.SuccessfulCopies -and $null -ne $p.SuccessfulCopyBytes) { $p.SuccessfulCopyBytes / 1GB }
                    }
                }
            })
        $next = $low = $high = $slope = $null
        $state = 'InsufficientEvidence'
        if ($y.Count -eq 8) {
            # Eight equally spaced points. Mean x=3.5, sum of squared deviations=42.
            $mean = ($y | Measure-Object -Average).Average
            $slope = 0.0
            for ($i = 0; $i -lt 8; $i++) { $slope += ($i - 3.5) * $y[$i] / 42.0 }
            $sse = 0.0
            for ($i = 0; $i -lt 8; $i++) { $sse += [math]::Pow($y[$i] - $mean - ($i - 3.5) * $slope, 2) }
            $margin = 2.447 * [math]::Sqrt($sse / 6 * (1 + 1 / 8 + 4.5 * 4.5 / 42))
            $estimate = $mean + 4.5 * $slope
            $cap = if ($signal -eq 'VM peak CPU %') { 100.0 } else { [double]::MaxValue }
            $next = [math]::Clamp($estimate, 0.0, $cap)
            $low = [math]::Clamp(($estimate - $margin), 0.0, $cap)
            $high = [math]::Clamp(($estimate + $margin), 0.0, $cap)
            $state = if ($null -ne $limit -and $next -ge $limit) { 'Review' } else { 'Estimate' }
        }
        [pscustomobject]@{
            Signal     = $signal
            Days       = $y.Count
            DailySlope = $slope
            Next       = $next
            Low        = $low
            High       = $high
            State      = $state
        }
    }
}

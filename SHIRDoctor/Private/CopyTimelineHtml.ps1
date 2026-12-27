function Format-SHIRCopyContext($Window) {
    if (!$Window) { return 'VM data unavailable' }
    $minutes = $Window.Minutes
    $coverage = if ($Window.Matched -lt $minutes) { 'Partial VM data' } else { 'VM' }
    "$coverage &middot; $(Format-SHIRCell $Window.Matched)/$minutes paired min &middot; Peak CPU $(Format-SHIRCell $Window.PeakCPU -Exact)% &middot; Min available memory $(Format-SHIRCell $Window.MinimumMB -Exact) MiB"
}

function Format-SHIRCopyGroup($Rows, $End, $Copies, $Windows) {
    $start = $Rows[0].Start
    $span = ($End - $start).Ticks
    $culture = [cultureinfo]::InvariantCulture
    $stamp = 'dd MMM yyyy HH:mm:ss.FFFFFFF'
    $clock = if ($start.Date -eq $End.Date) { 'HH:mm:ss.FFFFFFF' } else { $stamp }
    '<div class="copy-group">'
    "<h3 class='copy-scale'><span>$($start.ToString($stamp, $culture)) UTC</span> <span>to $($End.ToString($stamp, $culture)) UTC</span></h3>"
    '<ol class="copy-lanes" role="list">'
    $latest = $start
    for ($i = 0; $i -lt $Rows.Count; $i++) {
        $row = $Rows[$i]
        $copy = $Copies[$row.Index]
        $duration = $row.End - $row.Start
        $left = (100.0 * ($row.Start - $start).Ticks / $span).ToString('0.########', $culture)
        $width = (100.0 * $duration.Ticks / $span).ToString('0.########', $culture)
        # Half-open intervals that only touch are sequential.
        $overlap = $row.Start -lt $latest -or ($i + 1 -lt $Rows.Count -and $Rows[$i + 1].Start -lt $row.End)
        if ($row.End -gt $latest) { $latest = $row.End }
        $role = if ($copy.Role -is [string] -and $copy.Role -cmatch '\A(?:Delivery|Archive|Staging|Backup)\z') { $copy.Role } else { 'Unclassified' }
        $activity = Format-SHIRBoundedText $copy.Activity 80
        $status = Format-SHIRBoundedText $copy.Status 32
        $caption = @(
            Format-SHIRBoundedText $copy.Pipeline 80
            if ($copy.RunId) { "Run $(Format-SHIRBoundedText $copy.RunId 128)" }
            if ((Test-SHIRMeasurement $copy.RetryAttempt -Whole) -and $copy.RetryAttempt) { "Retry $(Format-SHIRCell $copy.RetryAttempt)" }
        )
        $timing = @(
            "$($row.Start.ToString($clock, $culture)) &ndash; $($row.End.ToString($clock, $culture)) UTC"
            "Elapsed $(Format-SHIRCell $duration.TotalSeconds) s"
            if ($overlap) { '<strong>Overlaps</strong>' }
        )
        $facts = @(
            if (Test-SHIRMeasurement $copy.Seconds) { "Copy $(Format-SHIRCell $copy.Seconds) s" }
            if (Test-SHIRMeasurement $copy.QueueSeconds) { "Queue $(Format-SHIRCell $copy.QueueSeconds -Exact) s" }
            if ($Windows) {
                $window = Get-SHIRWindowForCopy $Copies $Windows $row.Index -RequireBounds
                Format-SHIRCopyContext $window
            }
        )
        "<li><div><strong>$role &middot; $activity</strong><div class='note'>$($caption -join ' / ')</div><div class='note'>$status</div></div>"
        "<div class='note'>$($timing -join ' &middot; ')"
        "<div class='copy-track' aria-hidden='true'><span class='copy-bar $role' style='left:$left%;width:$width%'></span></div>"
        "$($facts -join ' &middot; ')</div></li>"
    }
    '</ol></div>'
}

function Format-SHIRCopyTimeline($Pipeline, $Windows, $Detailed) {
    $copies = $Pipeline.Copies
    if ($copies -isnot [array] -or !$copies.Count) { return }
    # The collector caps inspected activities at 20,000. Keep imported data bounded too.
    if ($copies.Count -gt 20000) { return '<p class="note">Copy execution timeline unavailable above 20,000 copies.</p>' }
    $timed = @(for ($index = 0; $index -lt $copies.Count; $index++) {
            $copy = $copies[$index]
            $from = ConvertTo-SHIRUtcDate $copy.StartUtc
            $to = ConvertTo-SHIRUtcDate $copy.EndUtc
            if ($null -ne $from -and $to -gt $from) {
                [pscustomobject]@{Start = $from; End = $to; Index = $index}
            }
        })
    $skipped = $copies.Count - $timed.Count
    if (!$timed.Count) {
        return "<p class='note'>Copy execution timeline unavailable. Missing or invalid start and end times for $skipped copies.</p>"
    }
    $shown = @($timed | Sort-Object Start, Index -Bottom 24)
    Format-SHIRDisclosure 'Copy execution timeline' $Detailed
    '<p class="note">Bars show elapsed activity time. Copy and queue durations are reported separately. Gaps over five minutes start a new UTC scale.</p>'
    if ($timed.Count -gt $shown.Count) { "<p class='note'>Showing the latest 24 of $($timed.Count) timed copies by start time.</p>" }
    if ($skipped) { "<p class='note'>Missing or invalid times &middot; $skipped omitted.</p>" }

    $first = 0
    $end = $shown[0].End
    for ($i = 1; $i -lt $shown.Count; $i++) {
        if (($shown[$i].Start - $end).TotalMinutes -gt 5) {
            Format-SHIRCopyGroup $shown[$first..($i - 1)] $end $copies $Windows
            $first = $i
        }
        if ($shown[$i].End -gt $end) { $end = $shown[$i].End }
    }
    Format-SHIRCopyGroup $shown[$first..($shown.Count - 1)] $end $copies $Windows
    '</details>'
}

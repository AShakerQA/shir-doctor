function Format-SHIRWriteCard($Pipeline) {
    $delivery = $Pipeline.RoleTotals | Where-Object Role -EQ Delivery
    $partial = $Pipeline.Incomplete
    if ($delivery) {
        $title = 'Delivery writes'
        $bytes = $delivery.Bytes
        $partial = $partial -or $delivery.WithBytes -ne $delivery.Copies
        $note = 'Mapped stages only'
    }
    else {
        $title = 'Observed writes'
        $bytes = $Pipeline.SuccessfulCopyBytes
        $partial = $partial -or $Pipeline.CopiesWithBytes -ne $Pipeline.SuccessfulCopies
        $note = 'All successful stages'
    }
    if ($partial) { $note = "Partial &middot; $note" }
    "<div><dt>$title</dt><dd>$(Format-SHIRSize $bytes)</dd><dd class='note'>$note</dd></div>"
}

function Format-SHIRDashboardHeader($Report, $View) {
    $a = $Report.Assessment
    $healthLabel = if ($Report.VM -or $Report.Requested.VM) { 'Runtime and VM' } else { 'Runtime health' }
    $tone = switch ($a.Health) { 'Healthy' { 'ok' } 'Critical' { 'bad' } default { 'warn' } }
    $coverage = if ($Report.Gaps -or $a.Missing -or $Report.Complete -eq $false) { 'Incomplete' }
    elseif ($Report.Complete -eq $true) { 'Complete' } else { 'Not assessed' }
    $unit = if ($Report.Hours -eq 1) { 'hour' } else { 'hours' }
    $end = ([datetimeoffset]$Report.EndUtc).UtcDateTime.ToString('dd MMM yyyy, HH:mm', [cultureinfo]::InvariantCulture)
    $viewName = if ($View -eq 'Detailed') { 'Detailed' } else { 'Compact' }
    '<header><div class="banner"><div class="brand"><svg width="30" height="22" viewBox="0 0 30 22" aria-hidden="true"><path d="M1 12h6l4-10 6 18 4-12 3 4h5" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linejoin="round"/></svg>'
    "SHIRDoctor <span>$viewName view</span></div><h1>$(Format-SHIRCell $Report.Runtime)</h1>"
    "<p>$(Format-SHIRCell $Report.Hours) $unit ending $end UTC</p></div>"
    '<dl class="metrics">'
    "<div><dt>$healthLabel</dt><dd class='$tone'>$(Format-SHIRCell $a.Health)</dd><dd class='note'>Required data: $coverage</dd></div>"
    $availability = $Report.Availability
    if ($availability) {
        $percent = if ($null -ne $availability.ObservedPercent) { "$(Format-SHIRCell $availability.ObservedPercent)%" } else { '&mdash;' }
        $note = if ($availability.MixedMinutes -or $availability.UnobservedMinutes) { 'Partial coverage' }
        else { "$(Format-SHIRCell $availability.OnlineMinutes) min online" }
        "<div><dt>Node availability</dt><dd>$percent</dd><dd class='note'>$note</dd></div>"
    }
    $p = $Report.Pipeline
    if ($p) {
        $note = if ($p.FactoryRuns -eq 0) { 'No updates' } else { "$(Format-SHIRCell $p.FactoryFailures) failed &middot; by update time" }
        "<div><dt>Factory runs succeeded</dt><dd>$(Format-SHIRCell $p.FactorySucceeded) / $(Format-SHIRCell $p.FactoryRuns)</dd><dd class='note'>$note</dd></div>"
        if ($p.SuccessfulCopies -or $p.RoleTotals) { Format-SHIRWriteCard $p }
    }
    if ($Report.VM) {
        $peak = if ($null -ne $Report.VM.PeakCPU) { "$(Format-SHIRCell $Report.VM.PeakCPU)%" } else { '&mdash;' }
        "<div><dt>Peak VM CPU</dt><dd>$peak</dd><dd class='note'>$(Format-SHIRCell $Report.VM.CPUSamples) min sampled$(Format-SHIRSignalNote $Report VMCPU)</dd></div>"
    }
    '</dl></header>'
}

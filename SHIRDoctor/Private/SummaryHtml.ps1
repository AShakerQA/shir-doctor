function Get-SHIRWriteSummary($Pipeline) {
    if (!(Test-SHIRRoleSummary $Pipeline -AllowLegacy)) {
        return [pscustomobject]@{ Title = 'Observed writes'; Size = '&mdash;'; Note = 'Inconsistent stage totals' }
    }
    $delivery = $Pipeline.RoleTotals | Where-Object { 'Delivery'.Equals($_.Role) }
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
    [pscustomobject]@{ Title = $title; Size = Format-SHIRSize $bytes; Note = $note }
}

function Format-SHIRWriteCard($Pipeline) {
    $writes = Get-SHIRWriteSummary $Pipeline
    "<div><dt>$($writes.Title)</dt><dd>$($writes.Size)</dd><dd class='note'>$($writes.Note)</dd></div>"
}

function Format-SHIRUtcStamp($Value, $Format) {
    $utc = ConvertTo-SHIRUtcDate $Value
    if ($null -ne $utc) { $utc.ToString($Format, [cultureinfo]::InvariantCulture) }
}

function Get-SHIRHeaderData($Report) {
    $a = $Report.Assessment
    $healthLabel = if ($Report.VM -or $Report.Requested.VM) { 'Runtime and VM' } else { 'Runtime health' }
    $tone = switch ($a.Health) { 'Healthy' { 'ok' } 'Critical' { 'bad' } default { 'warn' } }
    $coverage = if ($Report.Gaps -or $a.Missing -or $Report.Complete -eq $false) { 'Incomplete' }
    elseif ($Report.Complete -eq $true) { 'Complete' } else { 'Not assessed' }
    $unit = if ($Report.Hours -eq 1) { 'hour' } else { 'hours' }
    $end = Format-SHIRUtcStamp $Report.EndUtc 'dd MMM yyyy, HH:mm'
    $availability = if (Test-SHIRAvailabilityBreakdown $Report) { $Report.Availability }
    $p = $Report.Pipeline
    $vm = $Report.VM
    [pscustomobject]@{
        HealthLabel = $healthLabel
        Tone = $tone
        Coverage = $coverage
        Window = if ($end) { "$(Format-SHIRCell $Report.Hours) $unit ending $end UTC" } else { 'Window end unavailable' }
        Percent = if ($null -ne $availability.ObservedPercent) { "$(Format-SHIRCell $availability.ObservedPercent)%" } else { '&mdash;' }
        AvailabilityNote = if (!$availability) { 'Unverified availability' }
        elseif ($availability.MixedMinutes -or $availability.UnobservedMinutes) { 'Partial coverage' }
        else { "$(Format-SHIRCell $availability.OnlineMinutes) min online" }
        FactoryResult = "$(Format-SHIRCell $p.FactorySucceeded) / $(Format-SHIRCell $p.FactoryRuns)"
        FactoryNote = if ($p.FactoryRuns -eq 0) { 'No updates' } else { "$(Format-SHIRCell $p.FactoryFailures) failed &middot; by update time" }
        PeakCPU = if ($null -ne $vm.PeakCPU) { "$(Format-SHIRCell $vm.PeakCPU -Exact)%" } else { '&mdash;' }
        CPUNote = "$(Format-SHIRCell $vm.CPUSamples) min sampled$(Format-SHIRSignalNote $Report VMCPU)"
    }
}

function Format-SHIRDashboardHeader($Report, $View) {
    $data = Get-SHIRHeaderData $Report
    $viewName = if ($View -eq 'Detailed') { 'Detailed' } else { 'Compact' }
    '<header><div class="banner"><div class="brand"><svg width="30" height="22" viewBox="0 0 30 22" aria-hidden="true"><path d="M1 12h6l4-10 6 18 4-12 3 4h5" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linejoin="round"/></svg>'
    "SHIRDoctor <span>$viewName view</span></div><h1>$(Format-SHIRCell $Report.Runtime)</h1>"
    "<p>$($data.Window)</p></div>"
    '<dl class="metrics">'
    "<div><dt>$($data.HealthLabel)</dt><dd class='$($data.Tone)'>$(Format-SHIRCell $Report.Assessment.Health)</dd><dd class='note'>Required data: $($data.Coverage)</dd></div>"
    if ($Report.Availability) {
        "<div><dt>Node availability</dt><dd>$($data.Percent)</dd><dd class='note'>$($data.AvailabilityNote)</dd></div>"
    }
    $p = $Report.Pipeline
    if ($p) {
        "<div><dt>Factory runs succeeded</dt><dd>$($data.FactoryResult)</dd><dd class='note'>$($data.FactoryNote)</dd></div>"
        if ($p.SuccessfulCopies -or $p.RoleTotals) { Format-SHIRWriteCard $p }
    }
    if ($Report.VM) {
        "<div><dt>Peak VM CPU</dt><dd>$($data.PeakCPU)</dd><dd class='note'>$($data.CPUNote)</dd></div>"
    }
    '</dl></header>'
}

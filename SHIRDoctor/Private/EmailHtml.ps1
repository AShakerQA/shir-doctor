function Format-SHIREmailText($Value, $Limit = 100) {
    $text = [string]$Value -replace '[\p{Cc}\p{Cf}]', ' '
    if ($text.Length -gt $Limit) {
        if ([char]::IsHighSurrogate($text[$Limit - 1])) { $Limit-- }
        $text = $text.Substring(0, $Limit) + [char]0x2026
    }
    Format-SHIRCell $text
}

function Format-SHIREmailMetric($Label, $Value, $Note, $Color = '#122c47', [switch]$FullWidth) {
    $size = if ($FullWidth) { 'colspan="2" width="100%"' } else { 'width="50%"' }
    "<td $size valign='top' style='padding:14px;border:1px solid #dce5ea'>"
    "<div style='font-size:13px;color:#40586b'>$Label</div>"
    "<div style='font-size:21px;font-weight:bold;color:$Color;margin:4px 0'>$Value</div>"
    "<div style='font-size:12px;color:#506579'>$Note</div></td>"
}

function Format-SHIREmailMetricTable($Report, $Header) {
    $color = switch ($Header.Tone) { ok { '#086553' } bad { '#a32433' } default { '#904606' } }
    '<table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="border-collapse:collapse;table-layout:fixed"><tr>'
    $health = Format-SHIREmailText $Report.Assessment.Health 32
    Format-SHIREmailMetric $Header.HealthLabel $health "Required data: $($Header.Coverage)" $color -FullWidth:(!$Report.Availability)
    if ($Report.Availability) {
        Format-SHIREmailMetric 'Node availability' $Header.Percent $Header.AvailabilityNote
    }
    '</tr>'
    $p = $Report.Pipeline
    if ($p) {
        '<tr>'
        $hasWrites = $p.SuccessfulCopies -or $p.RoleTotals
        Format-SHIREmailMetric 'Factory runs succeeded' $Header.FactoryResult $Header.FactoryNote -FullWidth:(!$hasWrites)
        if ($hasWrites) {
            $writes = Get-SHIRWriteSummary $p
            Format-SHIREmailMetric $writes.Title $writes.Size $writes.Note
        }
        '</tr>'
    }
    $vm = $Report.VM
    if ($vm) {
        '<tr>'
        $memory = $vm.AvailableMemory
        Format-SHIREmailMetric 'Peak VM CPU' $Header.PeakCPU $Header.CPUNote
        Format-SHIREmailMetric 'Min available VM memory' (Format-SHIRMemory $memory.MinBytes) "$(Format-SHIRCell $memory.Samples) min sampled$(Format-SHIRSignalNote $Report VMMemory)"
        '</tr>'
    }
    '</table>'
}

function Format-SHIREmailReview($Report) {
    $items = @(Get-SHIRReviewItem $Report @(Get-SHIRReportGap $Report))
    Format-SHIRBriefHtml $Report.Brief
    if (!$items) { return }
    '<h2 style="font-size:18px;margin:0 0 12px">Attention required</h2>'
    foreach ($item in $items | Select-Object -First 3) {
        $badge = switch ($item.Level) {
            Critical { 'background-color:#fce0e4;color:#8d1731' }
            Advisory { 'background-color:#e2edf8;color:#214d70' }
            default { 'background-color:#ffedcd;color:#824100' }
        }
        "<p style='margin:12px 0 4px'><strong style='font-size:12px;padding:3px 6px;border-radius:4px;$badge'>$(Format-SHIREmailText $item.Level 16)</strong>"
        "<strong>$(Format-SHIREmailText $item.Title 160)</strong></p>"
        "<p style='margin:0 0 12px;color:#40586b'>$(Format-SHIREmailText $item.Action 280)</p>"
    }
    if ($items.Count -gt 3) { "<p>Showing 3 of $($items.Count) findings by severity.</p>" }
}

function Format-SHIREmailTransferTable($Report) {
    $p = $Report.Pipeline
    if (!$p -and !$Report.Requested.Pipeline) { return }
    '<h2 style="font-size:18px;margin:16px 0 10px">Copy stages on this runtime</h2>'
    if (!$p) { return '<p>Pipeline data unavailable.</p>' }
    if ($p.Incomplete) { '<p>Partial activity coverage. Some stages may be missing.</p>' }
    if (!$p.Copies) { return '<p>No copy stages observed.</p>' }

    $copies = @($p.Copies)
    $shown = @($copies.Where({ $_.Status -eq 'Failed' }, 'First', 5))
    if ($shown.Count -lt 5) { $shown += $copies.Where({ $_.Status -ne 'Failed' }, 'First', (5 - $shown.Count)) }
    $outcomes = "$(Format-SHIRCell $p.SuccessfulCopies) succeeded &middot; $(Format-SHIRCell $p.FailedCopies) failed"
    if ($copies.Count -gt 5) { $outcomes += " &middot; Showing 5 of $($copies.Count), failures first" }
    "<p style='margin:0 0 12px;color:#40586b'>$outcomes</p>"
    '<table aria-label="Copy stages" width="100%" cellpadding="4" cellspacing="0" style="font-size:13px;table-layout:fixed;border-collapse:collapse">'
    '<tr bgcolor="#eaf2f4"><th scope="col" width="34%" align="left">Activity</th><th scope="col" width="34%" align="left">Status</th><th scope="col" align="right">Written</th></tr>'
    foreach ($copy in $shown) {
        '<tr style="border-bottom:1px solid #dce5ea">'
        $details = Format-SHIREmailText $copy.Role 32
        $start = Format-SHIRUtcStamp $copy.StartUtc 'dd MMM HH:mm:ss'
        if ($start) { $details += " &middot; $start UTC" }
        "<td>$(Format-SHIREmailText $copy.Activity)<br><span style='color:#506579;font-size:12px'>$details</span></td>"
        "<td>$(Format-SHIREmailText $copy.Status 32)</td><td align='right'>$(Format-SHIRSize $copy.Bytes)</td></tr>"
    }
    '</table>'
}

function Format-SHIREmailAggregate($Summary) {
    '<table aria-label="Aggregate counts and health" width="100%" cellspacing="0" cellpadding="10" style="border-collapse:collapse">'
    foreach ($key in $Summary.Keys) {
        $label = $key -creplace '(?<=[a-z])([A-Z])', ' $1'
        "<tr style='border-bottom:1px solid #dce5ea'><th scope='row' align='left'>$label</th><td align='right'>$(Format-SHIRCell $Summary[$key])</td></tr>"
    }
    '</table>'
}

function ConvertTo-SHIREmail {
    param(
        [Parameter(Mandatory, ParameterSetName = 'Report')]$Report,
        [Parameter(Mandatory, ParameterSetName = 'Aggregate')]$Summary
    )

    '<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
    '<meta http-equiv="Content-Security-Policy" content="default-src ''none''; style-src ''unsafe-inline''; base-uri ''none''; form-action ''none''">'
    '<title>SHIRDoctor report</title></head><body style="margin:0;background-color:#eef3f6">'
    '<div role="main" style="font:15px/1.45 Arial,sans-serif;color:#122c47;word-wrap:break-word;overflow-wrap:anywhere">'
    '<table role="presentation" width="100%" cellspacing="0" cellpadding="0"><tr><td align="center" style="padding:12px 6px">'
    '<table role="presentation" width="100%" bgcolor="#ffffff" cellspacing="0" cellpadding="0" style="max-width:640px;table-layout:fixed;border-radius:12px;text-align:left">'
    '<tr><td style="padding:22px;border-radius:12px 12px 0 0;color:#ffffff;background-color:#102c49;background-image:linear-gradient(110deg,#081933,#104754)">'
    '<strong style="color:#85f2d6;text-transform:uppercase;letter-spacing:2px;font-size:13px">SHIRDoctor</strong>'
    if ($PSCmdlet.ParameterSetName -eq 'Aggregate') {
        '<h1 style="font-size:24px;margin:8px 0">Aggregate summary</h1></td></tr><tr><td style="padding:18px">'
        Format-SHIREmailAggregate $Summary
    }
    else {
        $header = Get-SHIRHeaderData $Report
        "<h1 style='font-size:24px;margin:8px 0'>$(Format-SHIREmailText $Report.Runtime)</h1>"
        "<div style='font-size:14px'>$($header.Window)</div></td></tr><tr><td>"
        Format-SHIREmailMetricTable $Report $header
        '</td></tr><tr><td style="padding:18px">'
        Format-SHIREmailReview $Report
        Format-SHIREmailTransferTable $Report
        '<p style="margin:16px 0 0;color:#506579;font-size:12px">A dash means unavailable. CPU peaks use one-minute averages. Writes do not confirm delivery.</p>'
    }
    '</td></tr></table></td></tr></table></div></body></html>'
}

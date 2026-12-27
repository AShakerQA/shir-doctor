function Format-SHIRCell($Value, [switch]$Exact) {
    if ($null -eq $Value -or "$Value" -eq '') { return '&mdash;' }
    if ($Value -is [datetime] -or $Value -is [datetimeoffset]) {
        return (ConvertTo-SHIRUtcDate $Value).ToString('yyyy-MM-dd HH:mm:ss', [cultureinfo]::InvariantCulture)
    }
    if ($Value -is [double] -or $Value -is [decimal] -or $Value -is [float]) {
        if (![double]::IsFinite($Value)) { return '&mdash;' }
        if ($Exact) { return $Value.ToString('G', [cultureinfo]::InvariantCulture) }
        $format = if ($Value -ne 0 -and [math]::Abs([double]$Value) -lt 0.01) { 'G3' } else { '#,0.##' }
        return $Value.ToString($format, [cultureinfo]::InvariantCulture)
    }
    [Net.WebUtility]::HtmlEncode([string]$Value)
}

function Format-SHIRBoundedText($Value, $Limit = 100) {
    $text = [string]$Value -replace '[\p{Cc}\p{Cf}]', ' '
    if ($text.Length -gt $Limit) {
        if ([char]::IsHighSurrogate($text[$Limit - 1])) { $Limit-- }
        $text = $text.Substring(0, $Limit) + [char]0x2026
    }
    Format-SHIRCell $text
}

function Format-SHIRMemory($Bytes) {
    if (!(Test-SHIRMeasurement $Bytes)) { return '&mdash;' }
    $value = [double]$Bytes / 1GB
    $format = if ($value -gt 0 -and $value -lt 0.01) { 'G3' } else { '#,0.00' }
    $value.ToString($format, [cultureinfo]::InvariantCulture) + ' GiB'
}

function Format-SHIRSignalNote($Report, $Signal) {
    $row = $Report.Coverage | Where-Object Signal -EQ $Signal
    if ($row.State -in 'Partial', 'Unreliable', 'Missing') { " &middot; $(Format-SHIRCell $row.State)" }
}

function Format-SHIRSize($Bytes) {
    if (!(Test-SHIRMeasurement $Bytes)) { return '&mdash;' }
    $units = 'B', 'KB', 'MB', 'GB', 'TB', 'PB', 'EB'
    $i = 0
    $value = [double]$Bytes
    while ($value -ge 1000 -and $i -lt $units.Count - 1) {
        $value /= 1000
        $i++
    }
    if (!$i) { return "$(Format-SHIRCell $value) B" }
    $value.ToString('0.00', [cultureinfo]::InvariantCulture) + ' ' + $units[$i]
}

function Format-SHIRDisclosure($Title, $Detailed) {
    $open = if ($Detailed) { ' open' }
    "<details$open><summary>$(Format-SHIRCell $Title)</summary>"
}

function Format-SHIRTable($Title, $Rows, $Columns) {
    if (!$Rows) { return }
    $label = Format-SHIRCell $Title
    "<div class='table'><h3>$label</h3><div class='scroll' tabindex='0' role='region' aria-label='$label'><table aria-label='$label'><thead><tr>"
    foreach ($field in $Columns.Keys) { "<th scope='col'>$(Format-SHIRCell $Columns[$field])</th>" }
    '</tr></thead><tbody>'
    foreach ($row in $Rows) {
        '<tr>'
        foreach ($field in $Columns.Keys) {
            $value = $row.$field
            $cell = switch ($field) {
                'Bytes' { Format-SHIRSize $value }
                'MinAvailableBytes' { Format-SHIRMemory $value }
                default {
                    if ($row.Name -eq 'AvailableMemory' -and $field -in 'Min', 'Mean', 'Max') {
                        Format-SHIRMemory $value
                    }
                    else {
                        # Rounding a near miss to its target would contradict the verdict.
                        $exact = $field -in 'Percent', 'Target', 'Limit', 'Observed', 'PeakCPU', 'VMCPU',
                            'Min', 'Max', 'MinimumMB', 'PeakQueue', 'QueueSeconds', 'ObservedPercent'
                        Format-SHIRCell $value -Exact:$exact
                    }
                }
            }
            "<td>$cell</td>"
        }
        '</tr>'
    }
    '</tbody></table></div></div>'
}

function Format-SHIRSection($Id, $Label, $Content) {
    if ($Content) { [pscustomobject]@{Id = $Id; Label = $Label; Content = $Content} }
}

function ConvertTo-SHIRHtml {
    param(
        $Report,
        [ValidateSet('Compact', 'Detailed')]$View = 'Compact',
        [ValidateSet('Plain', 'Branded')]$PrintStyle = 'Plain'
    )

    $detailed = $View -eq 'Detailed'
    $reviewLabel = if ($Report.Brief -and !$Report.Brief.Priorities) { 'Daily review' } else { 'Attention required' }
    $sections = @(
        Format-SHIRSection attention $reviewLabel (Format-SHIRAttention $Report $detailed)
        Format-SHIRSection infrastructure 'Infrastructure' (Format-SHIRHostSection $Report $detailed)
        Format-SHIRSection transfers 'Pipelines and transfers' (Format-SHIRTransferSection $Report $detailed)
        Format-SHIRSection capacity 'Capacity and resilience' (Format-SHIRPlanningSection $Report $detailed)
        Format-SHIRSection history 'History' (Format-SHIRHistorySection $Report $detailed)
        Format-SHIRSection evidence 'Evidence' (Format-SHIREvidenceSection $Report $detailed)
    )

    $parts = @(
        '<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
        '<meta http-equiv="Content-Security-Policy" content="default-src ''none''; style-src ''unsafe-inline''; base-uri ''none''; form-action ''none''">'
        "<title>$(Format-SHIRCell $Report.Runtime) | SHIRDoctor</title><style>"
        Get-SHIRReportStyle -PrintStyle $PrintStyle
        '</style></head><body><main id="top">'
        Format-SHIRDashboardHeader $Report $View
        if ($sections.Count -gt 1) {
            '<nav aria-label="Report sections">'
            foreach ($section in $sections) { "<a href='#$($section.Id)'>$($section.Label)</a>" }
            '</nav>'
        }
        foreach ($section in $sections) {
            "<section id='$($section.Id)'><h2>$($section.Label)</h2>"
            $section.Content
            '</section>'
        }
        '<footer><a href="#top">Back to top</a>Times in UTC. A dash means unavailable. Pickup delay is in seconds.'
        'CPU peaks use one-minute averages. P95 is the maximum for fewer than 20 samples.'
        'Power and job counts are snapshots. Factory failures are independent of runtime health.</footer></main></body></html>'
    )
    $parts -join [Environment]::NewLine
}

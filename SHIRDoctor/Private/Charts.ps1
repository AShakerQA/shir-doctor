function Get-SHIRHourlySeries {
    param($Metrics, $End, $Hours)
    $start = $End.AddHours(-$Hours)
    foreach ($name in 'CpuPercentage', 'AvailableMemory', 'QueueLength') {
        $points = @($Metrics | Where-Object Name -EQ $name | ForEach-Object { $_.Points })
        $series = Get-SHIRValidatedSeries $name $points $start $End
        $groups = $series.Minutes.Keys | Group-Object { [int][math]::Floor(($_ - $start).TotalHours) } -AsHashTable -AsString
        for ($i = 0; $i -lt $Hours; $i++) {
            $values = @(if ($groups) { foreach ($minute in $groups[[string]$i]) { $series.Minutes[$minute] } })
            [pscustomobject]@{
                Name     = $name
                StartUtc = $start.AddHours($i)
                Samples  = $values.Count
                Mean     = $(if ($values.Count) { ($values | Measure-Object -Average).Average })
            }
        }
    }
}

function ConvertTo-SHIRChart {
    param($Rows, [string]$Title, $Scale = 1, $Quality)
    $max = ($Rows.Mean | Measure-Object -Maximum).Maximum
    $width = 12 * $Rows.Count
    $label = [Net.WebUtility]::HtmlEncode($Title)
    "<article><h3>$label</h3>"
    if ($Quality -in 'Partial', 'Unreliable', 'Missing') { "<span class='badge warn'>$(Format-SHIRCell $Quality)</span>" }
    if ($null -eq $max) { '<p>No valid observations</p></article>'; return }
    $top = Format-SHIRCell ([double]$max / $Scale)
    "<p>Peak hourly mean $top</p><svg role='img' aria-label='$label hourly means' viewBox='0 0 $width 76' preserveAspectRatio='none'>"
    $x = 0
    foreach ($row in $Rows) {
        $time = ([datetimeoffset]$row.StartUtc).UtcDateTime.ToString('MM-dd HH:mm', [cultureinfo]::InvariantCulture)
        if ($null -eq $row.Mean) {
            "<rect x='$x' y='34' width='9' height='3' fill='#a16207'><title>$time UTC unavailable</title></rect>"
        }
        else {
            $h = if ($max -gt 0) { [int](70 * $row.Mean / $max) + 2 } else { 2 }
            $value = Format-SHIRCell ([double]$row.Mean / $Scale)
            "<rect x='$x' y='$(74-$h)' width='9' height='$h' fill='#087976'><title>$time UTC $value ($([int]$row.Samples)/60)</title></rect>"
        }
        $x += 12
    }
    '</svg><div class="axis"><span>Window start</span><span>End</span></div></article>'
}

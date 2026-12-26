function Test-SHIRMeasurement {
    param($Value, [switch]$Whole)
    if ($null -eq $Value -or $Value.GetType() -notin @([int], [long], [double], [float], [decimal], [short], [byte], [uint32], [uint64])) { return $false }
    if (![double]::IsFinite($Value) -or $Value -lt 0 -or [double]$Value -ge 9223372036854775808.0) { return $false }
    return (!$Whole -or $Value % 1 -eq 0)
}

function Assert-SHIRLocalPath {
    param([string]$Path)
    $provider = $drive = $null
    $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path, [ref]$provider, [ref]$drive)
    if ($provider.Name -ne 'FileSystem') { throw 'Use a filesystem path.' }
    foreach ($item in $resolved, ([IO.Path]::GetDirectoryName($resolved))) {
        if (!$item) { continue }
        try { $attributes = [IO.File]::GetAttributes($item) }
        catch [IO.FileNotFoundException] { continue }
        if ($attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked report paths are unsupported.' }
    }
}

function ConvertTo-SHIRRedactedSummary {
    param($Report, $Format)
    # Only fixed labels, validated enums and aggregate counts cross this boundary.
    $health = $Report.Assessment.Health
    if ($health -isnot [string] -or $health -cnotin 'Healthy', 'Warning', 'Critical', 'Unknown' -or
        $Report.Complete -isnot [bool]) { throw 'Invalid summary state.' }
    $summary = [ordered]@{
        Health       = $health
        Complete     = $Report.Complete
        OnlineNodes  = @($Report.Nodes | Where-Object Status -EQ Online).Count
        EvidenceGaps = @($Report.Gaps ?? @()).Count
    }
    if ($Report.Pipeline) {
        foreach ($key in 'FactoryRuns', 'FactoryFailures', 'SuccessfulCopies') {
            $number = $Report.Pipeline.$key
            if (!(Test-SHIRMeasurement $number -Whole)) { throw 'Invalid summary count.' }
            $summary[$key] = [long]$number
        }
    }
    switch ($Format) {
        Json { $summary | ConvertTo-Json }
        Markdown {
            '## SHIRDoctor aggregate summary'
            foreach ($key in $summary.Keys) { "- $key = $($summary[$key])" }
        }
        Html {
            '<!doctype html><html lang="en"><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src &#39;none&#39;"><title>SHIRDoctor</title><h1>SHIRDoctor aggregate summary</h1><dl>'
            foreach ($key in $summary.Keys) { "<dt>$key</dt><dd>$($summary[$key])</dd>" }
            '</dl></html>'
        }
    }
}

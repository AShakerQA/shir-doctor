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
    if ($health -isnot [string] -or $health -cnotmatch '\A(?:Healthy|Warning|Critical|Unknown)\z' -or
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
        Email { ConvertTo-SHIREmail -Summary $summary }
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

function Write-SHIRPrivateFile {
    param([string]$Path, [string[]]$Lines, [switch]$NoClobber)

    $ErrorActionPreference = 'Stop'
    Assert-SHIRLocalPath $Path
    $destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    $directory = [IO.Path]::GetDirectoryName($destination)
    $temp = [IO.Path]::Combine($directory, [IO.Path]::GetRandomFileName())
    $options = [IO.FileStreamOptions]::new()
    $options.Mode = [IO.FileMode]::CreateNew
    $options.Access = [IO.FileAccess]::Write
    $options.Share = [IO.FileShare]::None
    if (!$IsWindows) {
        $options.UnixCreateMode = [IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserWrite
    }

    # Close the private file before publishing it in the same directory.
    $stream = [IO.FileStream]::new($temp, $options)
    try {
        try {
            $text = [string]::Join([Environment]::NewLine, $Lines) + [Environment]::NewLine
            $stream.Write([Text.Encoding]::UTF8.GetBytes($text))
        }
        finally { $stream.Dispose() }
        [IO.File]::Move($temp, $destination, !$NoClobber)
    }
    catch {
        [IO.File]::Delete($temp)
        throw 'Could not write private SHIR file.'
    }
}

function Read-SHIRPrivateFile {
    param([string]$Path, [long]$MaxBytes, [ref]$RemainingBytes)

    $ErrorActionPreference = 'Stop'
    Assert-SHIRLocalPath $Path
    $source = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    $stream = [IO.File]::OpenRead($source)
    try {
        $length = $stream.Length
        if ($length -gt $MaxBytes) { throw 'File size limit exceeded.' }
        if ($RemainingBytes) {
            if ($length -gt $RemainingBytes.Value) { throw 'History size limit exceeded.' }
            $RemainingBytes.Value -= $length
        }
        $bytes = [byte[]]::new($length)
        $stream.ReadExactly($bytes, 0, $length)
        [Text.UTF8Encoding]::new($false, $true).GetString($bytes).TrimStart([char]0xFEFF)
    }
    finally { $stream.Dispose() }
}

function Assert-SHIRSnapshot {
    param($Report, [string]$Json, [datetime]$ExpectedEnd)

    try {
        $valid = Test-Json -Json $Json -SchemaFile "$PSScriptRoot/../daily.schema.json" -ErrorAction Stop
        $start = ([datetimeoffset]$Report.StartUtc).UtcDateTime
        $end = ([datetimeoffset]$Report.EndUtc).UtcDateTime
    }
    catch { throw 'Invalid daily snapshot.' }
    if (!$valid) { throw 'Invalid daily snapshot.' }
    if ($Report.Hours -ne 24 -or $end -ne $ExpectedEnd -or $start -ne $end.AddDays(-1)) {
        throw 'History window mismatch.'
    }
}

function Test-SHIRDailyEvidence {
    param($Report)

    if ($Report.Complete -isnot [bool] -or $Report.Gaps -isnot [array]) { return $false }
    if ($Report.Complete -ne ($Report.Gaps.Count -eq 0)) { return $false }
    foreach ($field in 'Critical', 'Warnings', 'Missing', 'Cautions') {
        $items = $Report.Assessment.$field
        if ($items -isnot [array]) { return $false }
        foreach ($item in $items) {
            if ($item -isnot [string] -or !$item.Trim()) { return $false }
        }
    }
    if ($null -ne $Report.Pipeline -and $Report.Pipeline.Incomplete -isnot [bool]) { return $false }
    if (!$Report.Complete) { return $true }
    if ($Report.Assessment.Missing.Count -or $Report.Pipeline.Incomplete) { return $false }
    foreach ($source in 'Pipeline', 'Guest', 'VM') {
        if ($Report.Requested.$source -and $null -eq $Report.$source) { return $false }
    }
    return $true
}

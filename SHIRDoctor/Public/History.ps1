function Save-SHIRHistory {
    <#
    .SYNOPSIS
    Save a new daily snapshot in an existing private directory without overwriting.
    .EXAMPLE
    Save-SHIRHistory $report ./private
    #>
    param([Parameter(Mandatory)]$Report, [Parameter(Mandatory)][string]$Directory, [switch]$KeepExisting)
    Assert-SHIRLocalPath $Directory
    $root = Get-Item -LiteralPath $Directory -ErrorAction Stop
    if ($root -isnot [IO.DirectoryInfo] -or $Report.Hours -ne 24) { throw 'Expected a directory and a daily report.' }
    try {
        $json = ConvertTo-Json -InputObject $Report -Depth 16 -WarningAction Stop -ErrorAction Stop
        $end = Get-SHIRMinute $Report.EndUtc
    }
    catch { throw 'Invalid daily snapshot.' }
    if ([Text.Encoding]::UTF8.GetByteCount($json + [Environment]::NewLine) -gt 16MB) {
        throw 'Daily snapshot exceeds 16 MiB.'
    }
    Assert-SHIRSnapshot $Report $json $end
    $stamp = $end.ToString('yyyyMMdd-HHmm')
    $dest = Join-Path $root.FullName "shir-$stamp.json"
    if ($KeepExisting -and [IO.File]::Exists($dest)) {
        $prior = Import-SHIRHistory $Directory $end.AddDays(1) | Select-Object -First 1
        if ($prior.Target -ne $Report.Target -or $prior.Runtime -ne $Report.Runtime -or (ConvertTo-SHIRUtcDate $prior.EndUtc) -ne $end) {
            throw 'Snapshot belongs to another target or cutoff.'
        }
        return $dest
    }
    Write-SHIRPrivateFile $dest $json -NoClobber
    $dest
}

function Import-SHIRHistory {
    <#
    .SYNOPSIS
    Load prior daily snapshots for an exact UTC cutoff from a trusted directory.
    .EXAMPLE
    Import-SHIRHistory ./private -EndUtc ([datetime]::UtcNow.Date)
    #>
    param(
        [Parameter(Mandatory)][string]$Directory,
        $EndUtc = [datetime]::UtcNow,
        [ValidateSet(7, 30)][int]$Days = 7
    )
    Assert-SHIRLocalPath $Directory
    $root = Get-Item -LiteralPath $Directory -ErrorAction Stop
    if ($root -isnot [IO.DirectoryInfo]) { throw 'Expected a directory.' }
    $cutoff = Get-SHIRMinute (ConvertTo-SHIRUtcBoundary $EndUtc)
    $remaining = 64MB
    foreach ($age in 1..$Days) {
        $time = $cutoff.AddDays(-$age)
        $file = Join-Path $root.FullName ('shir-' + $time.ToString('yyyyMMdd-HHmm') + '.json')
        if (![IO.File]::Exists($file)) { continue }
        if ([IO.File]::GetAttributes($file) -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked history file.' }
        try {
            $json = Read-SHIRPrivateFile $file 16MB ([ref]$remaining)
            $prior = ConvertFrom-Json -InputObject $json -Depth 20 -NoEnumerate -ErrorAction Stop
        }
        catch { throw 'Unreadable, malformed or oversized history snapshot.' }
        Assert-SHIRSnapshot $prior $json $time
        $prior
    }
}

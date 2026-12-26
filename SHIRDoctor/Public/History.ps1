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
    $json = ConvertTo-Json -InputObject $Report -Depth 16
    if (!(Test-Json -Json $json -SchemaFile "$PSScriptRoot/../daily.schema.json" -ErrorAction Stop)) { throw 'Invalid daily report.' }
    $stamp = ([datetimeoffset]$Report.EndUtc).UtcDateTime.ToString('yyyyMMdd-HHmm')
    $dest = Join-Path $root.FullName "shir-$stamp.json"
    if ($KeepExisting -and [IO.File]::Exists($dest)) {
        $prior = Import-SHIRHistory $Directory ([datetimeoffset]$Report.EndUtc).AddDays(1) | Select-Object -First 1
        if ($prior.Target -ne $Report.Target -or $prior.Runtime -ne $Report.Runtime -or $prior.EndUtc -ne $Report.EndUtc) {
            throw 'Snapshot belongs to another target or cutoff.'
        }
        return $dest
    }
    $temp = Join-Path $root.FullName ([guid]::NewGuid().ToString() + '.tmp')
    $stream = [IO.File]::Open($temp, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        try { $stream.Write([Text.Encoding]::UTF8.GetBytes($json)) }
        finally { $stream.Dispose() }
        [IO.File]::Move($temp, $dest)
    }
    catch {
        [IO.File]::Delete($temp)
        throw
    }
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
        [datetimeoffset]$EndUtc = [datetimeoffset]::UtcNow,
        [ValidateSet(7, 30)][int]$Days = 7
    )
    Assert-SHIRLocalPath $Directory
    $root = Get-Item -LiteralPath $Directory -ErrorAction Stop
    if ($root -isnot [IO.DirectoryInfo]) { throw 'Expected a directory.' }
    foreach ($age in 1..$Days) {
        $time = (Get-SHIRMinute $EndUtc).AddDays(-$age)
        $file = Join-Path $root.FullName ('shir-' + $time.ToString('yyyyMMdd-HHmm') + '.json')
        if (![IO.File]::Exists($file)) { continue }
        if ([IO.File]::GetAttributes($file) -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked history file.' }
        $json = [IO.File]::ReadAllText($file)
        if (!(Test-Json -Json $json -SchemaFile "$PSScriptRoot/../daily.schema.json" -ErrorAction Stop)) { throw 'Invalid history.' }
        $prior = ConvertFrom-Json -InputObject $json -ErrorAction Stop
        if ($prior.Hours -ne 24 -or ([datetimeoffset]$prior.EndUtc).UtcDateTime -ne $time) { throw 'History window mismatch.' }
        $prior
    }
}

function Save-SHIRHistory {
    <#
    .SYNOPSIS
    Save a new daily snapshot in an existing private directory without overwriting.
    .EXAMPLE
    Save-SHIRHistory $report ./private
    #>
    param([Parameter(Mandatory)]$Report,[Parameter(Mandatory)][string]$Directory)
    $root=Get-Item -LiteralPath $Directory -ErrorAction Stop
    if ($root -isnot [IO.DirectoryInfo] -or $Report.Hours -ne 24) { throw 'Expected a directory and a daily report.' }
    $json=ConvertTo-Json -InputObject $Report -Depth 16
    if (!(Test-Json -Json $json -SchemaFile "$PSScriptRoot/../daily.schema.json" -ErrorAction Stop)) { throw 'Invalid daily report.' }
    $stamp=([datetimeoffset]$Report.EndUtc).UtcDateTime.ToString('yyyyMMdd-HHmm')
    $dest=Join-Path $root.FullName "shir-$stamp.json"
    $temp=Join-Path $root.FullName ([guid]::NewGuid().ToString()+'.tmp')
    try {
        [IO.File]::WriteAllText($temp,$json)
        [IO.File]::Move($temp,$dest)
    } finally { [IO.File]::Delete($temp) }
    $dest
}

function Import-SHIRHistory {
    <#
    .SYNOPSIS
    Load prior daily snapshots for an exact UTC cutoff from a trusted directory.
    .EXAMPLE
    Import-SHIRHistory ./private -EndUtc ([datetime]::UtcNow.Date)
    #>
    param([Parameter(Mandatory)][string]$Directory,[datetimeoffset]$EndUtc=[datetimeoffset]::UtcNow,[ValidateSet(7,30)][int]$Days=7)
    $root=Get-Item -LiteralPath $Directory -ErrorAction Stop
    if ($root -isnot [IO.DirectoryInfo]) { throw 'Expected a directory.' }
    foreach ($age in 1..$Days) {
        $time=(Get-SHIRMinute $EndUtc).AddDays(-$age)
        $file=Join-Path $root.FullName ('shir-'+$time.ToString('yyyyMMdd-HHmm')+'.json')
        if (![IO.File]::Exists($file)) { continue }
        $json=[IO.File]::ReadAllText($file)
        if (!(Test-Json -Json $json -SchemaFile "$PSScriptRoot/../daily.schema.json" -ErrorAction Stop)) { throw 'Invalid history.' }
        $prior=ConvertFrom-Json -InputObject $json -ErrorAction Stop
        if ($prior.Hours -ne 24 -or ([datetimeoffset]$prior.EndUtc).UtcDateTime -ne $time) { throw 'History window mismatch.' }
        $prior
    }
}

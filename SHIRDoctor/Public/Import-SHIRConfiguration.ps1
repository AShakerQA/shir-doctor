function Import-SHIRConfiguration {
    <#
    .SYNOPSIS
    Validate a schema 1 health request and return safe splatting parameters.
    .EXAMPLE
    $options = Import-SHIRConfiguration ./examples/health.json
    Invoke-SHIRHealthReport @options
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $schema = Join-Path $PSScriptRoot '../health.schema.json'
    $json = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
    if (!(Test-Json -Json $json -SchemaFile $schema -ErrorAction SilentlyContinue)) {
        throw 'Invalid SHIRDoctor schema 1 configuration.'
    }
    $params = ConvertFrom-Json -InputObject $json -AsHashtable
    $params.Remove('Schema')
    return $params
}

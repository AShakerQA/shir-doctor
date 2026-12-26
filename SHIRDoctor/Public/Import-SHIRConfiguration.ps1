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
    try {
        $json = Read-SHIRPrivateFile $Path 64KB
        $params = ConvertFrom-Json -InputObject $json -Depth 2 -AsHashtable -ErrorAction Stop
        if (!(Test-Json -Json $json -SchemaFile $schema -ErrorAction Stop)) { throw 'Invalid configuration.' }
        # The flat schema permits one value per option.
        $document = [Text.Json.JsonDocument]::Parse($json)
        try {
            if (@($document.RootElement.EnumerateObject()).Count -ne $params.psbase.Count) { throw 'Duplicate option.' }
        }
        finally { $document.Dispose() }
        Assert-SHIRTarget $params.ResourceGroupName $params.DataFactoryName $params.IntegrationRuntimeName
        if ($params.VMName) { Assert-SHIRResourceName VM $params.VMName }
        if ($params.VMResourceGroup) { Assert-SHIRResourceName Group $params.VMResourceGroup }
    }
    catch { throw 'Invalid SHIRDoctor schema 1 configuration.' }
    $params.Remove('Schema')
    return $params
}

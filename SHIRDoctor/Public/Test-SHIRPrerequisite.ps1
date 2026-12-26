function Test-SHIRPrerequisite {
    <#
    .SYNOPSIS
    Probe one hour of monitoring data and at most one pipeline run.
    .EXAMPLE
    Test-SHIRPrerequisite rg factory runtime -VMName vm -IncludePipeline
    #>
    param(
        [Parameter(Mandatory)][string]$ResourceGroupName,
        [Parameter(Mandatory)][string]$DataFactoryName,
        [Parameter(Mandatory)][string]$IntegrationRuntimeName,
        [string]$VMName,
        [string]$VMResourceGroup = $ResourceGroupName,
        [switch]$IncludePipeline,
        [guid]$WorkspaceId,
        [string]$SubscriptionId,
        $Context
    )
    if (!$Context) {
        try { $Context = Get-AzContext -ErrorAction Stop }
        catch { throw 'Unable to read the Azure context. Check Az.Accounts and sign in.' }
    }
    if (!$Context.Subscription.Id -or ($SubscriptionId -and $SubscriptionId -ne $Context.Subscription.Id)) {
        throw 'Missing or unexpected Azure subscription.'
    }
    $modules = @('Az.Accounts', 'Az.Monitor', 'Az.DataFactory')
    if ($VMName) { $modules += 'Az.Compute' }
    if ($WorkspaceId) { $modules += 'Az.OperationalInsights' }
    $dependencies = @(foreach ($name in $modules) {
            $installed = Get-Module -ListAvailable -Name $name | Sort-Object Version -Descending | Select-Object -First 1
            [pscustomobject]@{Name = $name; Available = [bool]$installed; Version = $installed.Version }
        })
    $params = @{
        ResourceGroupName      = $ResourceGroupName
        DataFactoryName        = $DataFactoryName
        IntegrationRuntimeName = $IntegrationRuntimeName
        Context                = $Context
        LookbackHours          = 1
        VMName                 = $VMName
        VMResourceGroup        = $VMResourceGroup
        IncludePipeline        = $IncludePipeline
        MaxRuns                = 1
    }
    if ($WorkspaceId) { $params.WorkspaceId = $WorkspaceId; $params.IncludeGuestMetrics = $true }
    $report = Invoke-SHIRDailyReport @params
    $checks = @(foreach ($errorItem in $report.CollectionErrors) {
            [pscustomobject]@{Check = $errorItem.Metric; Result = $errorItem.Code }
        })
    if ($IncludePipeline) {
        $state = if (!$report.Pipeline) { 'QueryFailed' } elseif (!$report.Pipeline.FactoryRuns) { 'NoRecentRun' }
        elseif ($report.Pipeline.RunsFailedToInspect) { 'InspectionFailed' } else { 'Inspected' }
        $checks += [pscustomobject]@{Check = 'Activity'; Result = $state }
    }
    foreach ($key in $report.Guest.Sources.Keys) {
        $checks += [pscustomobject]@{
            Check  = $key
            Result = ($report.Guest.QueryErrors[$key] ?? $report.Guest.Sources[$key])
        }
    }
    $gaps = @($report.Gaps | Where-Object { $_ -ne 'Pipeline detail incomplete' })
    $ready = !($dependencies.Available -contains $false -or $gaps -or $report.Assessment.Cautions -or
        ($IncludePipeline -and ($state -ne 'Inspected' -or ($report.Pipeline.Incomplete -and !$report.Pipeline.RunsNotSelected))))
    [pscustomobject]@{
        Readiness      = $(if ($ready) { 'Ready' } else { 'Partial' })
        Dependencies   = $dependencies
        Checks         = $checks
        Gaps           = $gaps
        Cautions       = $report.Assessment.Cautions
        ActivityErrors = $report.Pipeline.InspectionErrors
        NodeCount      = @($report.Nodes).Count
    }
}

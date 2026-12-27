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
    if (!$Context) { $Context = Get-SHIRAzContext }
    if (!$Context.Subscription.Id -or ($SubscriptionId -and $SubscriptionId -ne $Context.Subscription.Id)) {
        throw 'Missing or unexpected Azure subscription.'
    }
    $modules = Get-SHIRAzModuleName $VMName $WorkspaceId
    $dependencies = @(foreach ($name in $modules) {
            $installed = Get-Module -ListAvailable -Name $name | Sort-Object Version -Descending | Select-Object -First 1
            [pscustomobject]@{
                Name      = $name
                Available = [bool]$installed
                Version   = $installed.Version
                Guidance  = if (!$installed) { "Install $name from your approved source and rerun Test-SHIRPrerequisite." }
            }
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
        elseif ($report.Pipeline.RunsFailedToInspect) { 'InspectionFailed' }
        # Sampling just one run deliberately leaves other runs uninspected.
        # Never let that cap mask a failure on the selected run.
        elseif ((Get-SHIRFieldName $report.Pipeline.InspectionErrors) -or
            ($report.Pipeline.Incomplete -and !$report.Pipeline.RunsNotSelected)) { 'Incomplete' }
        else { 'Inspected' }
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
        ($IncludePipeline -and $state -ne 'Inspected'))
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

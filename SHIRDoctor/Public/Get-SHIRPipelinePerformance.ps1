function Get-SHIRPipelinePerformance {
    <#
    .SYNOPSIS
    Summarize factory failures and attributed copy throughput.
    .EXAMPLE
    Get-SHIRPipelinePerformance rg-demo adf-demo ir-demo
    #>
    param(
        [string]$ResourceGroupName,
        [string]$DataFactoryName,
        [string]$IntegrationRuntimeName,
        [ValidateRange(1, 168)][int]$LookbackHours = 24,
        [ValidateRange(1, 5000)][int]$MaxRuns = 100,
        $Context = (Get-SHIRAzContext),
        [datetime]$End = [datetime]::UtcNow,
        [hashtable]$ActivityRoles = @{}
    )
    Assert-SHIRTarget $ResourceGroupName $DataFactoryName $IntegrationRuntimeName
    $roleMap = Assert-SHIRRoleMap $ActivityRoles -PassThru
    $scope = @{
        ResourceGroupName = $ResourceGroupName
        DataFactoryName   = $DataFactoryName
    }
    $End = ConvertTo-SHIRUtcDate $End
    $start = $End.AddHours(-$LookbackHours)
    $runs = @(Invoke-SHIRRead Get-AzDataFactoryV2PipelineRun ($scope + @{LastUpdatedAfter = $start; LastUpdatedBefore = $End }) $Context -MaxResults 50000)
    # Keep validation and the initial Azure read outside the aggregation error boundary.
    try {
        Get-SHIRPipelineSummary $runs $scope $start $End $MaxRuns $Context $IntegrationRuntimeName $roleMap
    }
    catch [IO.InvalidDataException] {
        $failure = [InvalidOperationException]::new('Pipeline aggregation failed. Check the returned activity and run data.')
        $failure.Data['SHIRCode'] = 'ConflictingRun'
        throw $failure
    }
    catch { throw 'Pipeline aggregation failed. Check the returned activity and run data.' }
}

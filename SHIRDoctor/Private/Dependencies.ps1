function Get-SHIRDependencyMap($Group, $Factory, $Context) {
    $scope = @{ResourceGroupName = $Group; DataFactoryName = $Factory }
    $edges = [Collections.Generic.List[object]]::new()
    $errors = @()
    $maxDepth = 32
    $maxEdges = 10000
    function Add-Reference($From, $Kind, $Ref) {
        if ($null -eq $Ref) { return }
        if ($edges.Count -ge $maxEdges) { throw [System.IO.InvalidDataException]::new('Edge limit reached.') }
        $label = $Ref.ReferenceName
        $known = $label -is [string] -and $label.Trim() -and !$label.StartsWith('@')
        $target = if ($known) { "$Kind/$label" } else { "$Kind/(unresolved)" }
        $edges.Add([pscustomobject]@{Source = $From; Target = $target; Resolved = [bool]$known })
    }
    function Read-ActivityTree($Parent, $Activities, $Depth = 1) {
        if ($Depth -gt $maxDepth) { throw [System.IO.InvalidDataException]::new('Activity depth limit reached.') }
        foreach ($step in $Activities) {
            if (!$step.Name) { continue }
            $path = "$Parent/$($step.Name)"
            Add-Reference $Parent Activity @{ReferenceName = $path }
            $source = "Activity/$path"
            foreach ($ref in $step.Inputs) { Add-Reference $source Dataset $ref }
            foreach ($ref in $step.Outputs) { Add-Reference $source Dataset $ref }
            Add-Reference $source Pipeline $step.Pipeline
            Add-Reference $source LinkedService $step.LinkedServiceName
            foreach ($field in 'Activities', 'IfTrueActivities', 'IfFalseActivities', 'DefaultActivities') {
                if ($step.$field) { Read-ActivityTree $source $step.$field ($Depth + 1) }
            }
            foreach ($branch in $step.Cases) {
                if ($branch.Activities) { Read-ActivityTree $source $branch.Activities ($Depth + 1) }
            }
        }
    }
    foreach ($kind in 'Pipeline', 'Dataset', 'LinkedService', 'Trigger') {
        try {
            $items = Invoke-SHIRRead "Get-AzDataFactoryV2$kind" $scope $Context
            foreach ($item in $items) {
                $name = $item.("${kind}Name") ?? $item.Name
                $props = $item.Properties ?? $item
                switch ($kind) {
                    Pipeline { Read-ActivityTree "Pipeline/$name" $props.Activities }
                    Dataset { Add-Reference "Dataset/$name" LinkedService $props.LinkedServiceName }
                    LinkedService { Add-Reference "LinkedService/$name" Runtime $props.ConnectVia }
                    Trigger {
                        foreach ($ref in $props.Pipelines) { Add-Reference "Trigger/$name" Pipeline $ref.PipelineReference }
                        Add-Reference "Trigger/$name" Pipeline $props.Pipeline.PipelineReference
                    }
                }
            }
        }
        catch [System.IO.InvalidDataException] {
            $errors += "$kind/Limit"
            break
        }
        catch { $errors += "$kind/$(Get-SHIRFailureCode $_)" }
    }
    [pscustomobject]@{
        Edges      = $edges.ToArray()
        Errors     = $errors
        Unresolved = @($edges | Where-Object Resolved -EQ $false).Count
    }
}

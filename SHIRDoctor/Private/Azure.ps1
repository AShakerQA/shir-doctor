function Get-SHIRAzContext {
    try { Get-AzContext -ErrorAction Stop }
    catch [System.Management.Automation.CommandNotFoundException] {
        throw 'Get-AzContext is unavailable. Install Az.Accounts from your approved source and sign in.'
    }
    catch { throw 'Unable to read the Azure context. Check Az.Accounts and sign in.' }
}

function Get-SHIRAzModuleName($VM, $Guest) {
    'Az.Accounts', 'Az.Monitor', 'Az.DataFactory'
    if ($VM) { 'Az.Compute' }
    if ($Guest) { 'Az.OperationalInsights' }
}

function Invoke-SHIRRead {
    param(
        [ValidateSet(
            'Get-AzActivityLog',
            'Get-AzDataCollectionRuleAssociation',
            'Get-AzDataFactoryV2',
            'Get-AzDataFactoryV2ActivityRun',
            'Get-AzDataFactoryV2Dataset',
            'Get-AzDataFactoryV2IntegrationRuntime',
            'Get-AzDataFactoryV2IntegrationRuntimeMetric',
            'Get-AzDataFactoryV2LinkedService',
            'Get-AzDataFactoryV2Pipeline',
            'Get-AzDataFactoryV2PipelineRun',
            'Get-AzDataFactoryV2Trigger',
            'Get-AzDiagnosticSetting',
            'Get-AzMetric',
            'Get-AzMetricAlertRuleV2',
            'Get-AzVM',
            'Get-AzVMExtension',
            'Invoke-AzOperationalInsightsQuery'
        )]
        [string]$Command,
        [hashtable]$Arguments,
        $Context,
        [ValidateRange(1, 50000)][int]$MaxResults
    )
    if (!$Context.Subscription.Id) { throw 'An authenticated Azure context is required.' }
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            if (!$MaxResults) {
                $response = & $Command @Arguments -DefaultProfile $Context -ErrorAction Stop -WarningAction SilentlyContinue
                return $response
            }
            $response = @(& $Command @Arguments -DefaultProfile $Context -ErrorAction Stop -WarningAction SilentlyContinue |
                    Select-Object -First ($MaxResults + 1))
            if ($response.Count -le $MaxResults) { return $response }
            break
        }
        catch {
            if ($attempt -eq 3 -or $_.Exception.Response.StatusCode -notin 429, 500, 502, 503, 504) {
                $code = switch ([int]$_.Exception.Response.StatusCode) {
                    401 { 'Unauthenticated' }
                    403 { 'AccessDenied' }
                    404 { 'NotFound' }
                    429 { 'Throttled' }
                    500 { 'ServiceError' }
                    502 { 'ServiceError' }
                    503 { 'ServiceError' }
                    504 { 'Timeout' }
                    default { 'CollectionFailed' }
                }
                if ($_.Exception -is [System.Management.Automation.CommandNotFoundException]) { $code = 'MissingCommand' }
                $failure = [InvalidOperationException]::new("Azure read failed ($Command). $code")
                $failure.Data['SHIRCode'] = $code
                throw $failure
            }
            $delay = $_.Exception.Response.Headers.RetryAfter.Delta.TotalSeconds
            Start-Sleep -Seconds ([math]::Min(60.0, [math]::Max([double]$delay, [math]::Pow(2, $attempt - 1))))
        }
    }
    $failure = [InvalidOperationException]::new('Azure read exceeded the reporting limit.')
    $failure.Data['SHIRCode'] = 'EvidenceLimit'
    throw $failure
}

function Read-SHIRMetricSeries($Query, $Context) {
    # Resolve the provider's identities before unwrapping Data. Gather every
    # block for a metric so minute validation sees retries and conflicts.
    $series = @{}
    $names = @($Query.MetricName)
    foreach ($block in Invoke-SHIRRead Get-AzMetric $Query $Context) {
        $name = $block.Name.Value ?? $block.Name
        if ($names.Count -eq 1) {
            if ($null -ne $name -and ($name -isnot [string] -or
                !$names[0].Equals($name, [StringComparison]::OrdinalIgnoreCase))) {
                $failure = [InvalidOperationException]::new('Unexpected Azure metric identity.')
                $failure.Data['SHIRCode'] = 'InvalidMetricIdentity'
                throw $failure
            }
            $name = $names[0]
        }
        # An unnamed batch cannot be attributed. Missing counters use the existing single read fallback.
        if ($name -isnot [string] -or $name -notin $names -or !$block.Data) { continue }
        if (!$series.ContainsKey($name)) { $series[$name] = [Collections.Generic.List[object]]::new() }
        $series[$name].AddRange([object[]]$block.Data)
    }
    return $series
}

function Test-SHIRVMIdentity($Response, $Group, $VMName, $Context, [switch]$Extension) {
    # Some SDK shapes omit identity fields. Any supplied field must agree
    # with the request, including the subscription when a resource ID exists.
    $expected = "/subscriptions/$($Context.Subscription.Id)/resourceGroups/$Group/providers/Microsoft.Compute/virtualMachines/$VMName"
    $nameField = if ($Extension) { 'VMName' } else { 'Name' }
    foreach ($item in $Response) {
        $name = $item.$nameField
        if (($null -ne $name -and ($name -isnot [string] -or !$VMName.Equals($name, [StringComparison]::OrdinalIgnoreCase))) -or
            ($null -ne $item.ResourceGroupName -and ($item.ResourceGroupName -isnot [string] -or
                !$Group.Equals($item.ResourceGroupName, [StringComparison]::OrdinalIgnoreCase)))) { return $false }
        foreach ($id in $item.Id, $item.ResourceId) {
            if ($null -eq $id) { continue }
            if ($id -isnot [string]) { return $false }
            if ($Extension) {
                $prefix = "$expected/extensions/"
                if (!$id.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) -or
                    $id.Substring($prefix.Length) -cnotmatch '\A[^/]+\z') { return $false }
            }
            elseif (!$expected.Equals($id, [StringComparison]::OrdinalIgnoreCase)) { return $false }
        }
    }
    return $true
}

function Get-SHIRMonitorAgent($Group, $VMName, $Context) {
    $rows = Invoke-SHIRRead Get-AzVMExtension @{ResourceGroupName = $Group; VMName = $VMName} $Context
    $state = 'NotDetected'
    $succeeded = 0
    foreach ($row in $rows) {
        $kind = $row.ExtensionType
        if ($kind -isnot [string] -or (!$kind.Equals('AzureMonitorWindowsAgent', [StringComparison]::OrdinalIgnoreCase) -and
            !$kind.Equals('AzureMonitorLinuxAgent', [StringComparison]::OrdinalIgnoreCase))) { continue }
        $value = $row.ProvisioningState
        $known = foreach ($label in 'Succeeded','Failed','Canceled','Creating','Updating','Deleting') {
            if ($value -is [string] -and $label.Equals($value, [StringComparison]::OrdinalIgnoreCase)) { $label }
        }
        if (!$known -or !(Test-SHIRVMIdentity $row $Group $VMName $Context -Extension) -or
            ($state -ne 'NotDetected' -and $state -ne $known)) {
            # Never select a successful or failed row by provider response order.
            return @{State = 'Unknown'; Succeeded = $null}
        }
        $state = $known
        if ($state -eq 'Succeeded') { $succeeded++ }
    }
    return @{State = $state; Succeeded = $succeeded}
}

function Get-SHIRWindow {
    param($End, $Hours)
    # Query only complete minutes, including when a caller supplies seconds.
    $End = Get-SHIRMinute $End
    @{
        StartTime       = $End.AddHours(-$Hours)
        EndTime         = $End
        TimeGrain       = [timespan]::FromMinutes(1)
        AggregationType = 'Average'
    }
}

function Get-SHIRFailureCode {
    param($Failure)
    $code = $Failure.Exception.Data['SHIRCode']
    if ($code -in 'Unauthenticated', 'AccessDenied', 'NotFound', 'Throttled', 'ServiceError', 'Timeout', 'MissingCommand', 'EvidenceLimit', 'InvalidNodeIdentity', 'InvalidMetricIdentity', 'ConflictingRun') { return $code }
    'CollectionFailed'
}

function Get-SHIRAlertScope {
    param([string]$ResourceGroupName, [switch]$FactoryGroupAlertsOnly)

    if (!$FactoryGroupAlertsOnly) { return @{} }
    if ([string]::IsNullOrWhiteSpace($ResourceGroupName) -or $ResourceGroupName -match '[*?\[\]]') {
        throw 'Specify a single resource group.'
    }
    @{ ResourceGroupName = $ResourceGroupName }
}

function Get-SHIRFactoryAlert {
    param($FactoryId, $Scope, $Context)

    # A rule can live in another group. Always check its target resource ID.
    foreach ($rule in Invoke-SHIRRead Get-AzMetricAlertRuleV2 $Scope $Context) {
        if ($rule.Enabled -isnot [bool] -or !$rule.Enabled) { continue }
        foreach ($target in $rule.Scopes) {
            if ($target -is [string] -and $FactoryId.Equals($target, [StringComparison]::OrdinalIgnoreCase)) {
                $rule
                break
            }
        }
    }
}

function Test-SHIRAlertMetric($Rule, $Signal) {
    $expected = "IntegrationRuntime$Signal"
    foreach ($criterion in $Rule.Criteria) {
        $name = $criterion.MetricName
        if ($name -is [string] -and $expected.Equals($name, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Test-SHIRAlertReference($Rule) {
    # Inspect each action separately. An array of empty references is truthy.
    foreach ($actions in $Rule.Actions, $Rule.Action, $Rule) {
        foreach ($action in $actions) {
            if (Test-SHIRAttributionLabel $action.ActionGroupId) { return $true }
        }
    }
    return $false
}

function Assert-SHIRResourceName {
    param($Kind, $Name)

    # These values become individual resource ID segments or exact Az selectors.
    $pattern = switch ($Kind) {
        Group   { '\A[\p{L}\p{Nd}_.()-]{1,90}\z' }
        Factory { '\A[A-Za-z0-9-]{1,63}\z' }
        Runtime { '\A[A-Za-z0-9-]{1,63}\z' }
        VM      { '\A[A-Za-z0-9_.-]{1,64}\z' }
        Node    { '\A[A-Za-z0-9_.-]{1,255}\z' }
        default { throw 'Unknown resource type.' }
    }
    if ($Name -isnot [string] -or $Name -cnotmatch $pattern -or $Name -in '.', '..') {
        throw "Expected one explicit $Kind name."
    }
}

function Assert-SHIRTarget {
    param($Group, $Factory, $Runtime)

    Assert-SHIRResourceName Group $Group
    Assert-SHIRResourceName Factory $Factory
    Assert-SHIRResourceName Runtime $Runtime
}

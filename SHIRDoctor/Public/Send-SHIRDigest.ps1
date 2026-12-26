function Send-SHIRDigest {
    <#
    .SYNOPSIS
    Post a minimal Adaptive Card once per UTC report day and health state.
    .EXAMPLE
    Send-SHIRDigest $report $secret 'example.environment.api.powerplatform.com' ./receipt.local.json -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]$Report,
        [Parameter(Mandatory)][securestring]$Webhook,
        [Parameter(Mandatory)][string]$AllowedHost,
        [Parameter(Mandatory)][string]$StatePath
    )
    Assert-SHIRLocalPath $StatePath
    $uri = $null
    $credential = [pscredential]::new('url', $Webhook)
    $valid = [uri]::TryCreate($credential.GetNetworkCredential().Password, [UriKind]::Absolute, [ref]$uri)
    if (!$valid -or $uri.Scheme -ne 'https' -or $uri.Host -ne $AllowedHost -or
        $uri.UserInfo -or $uri.Fragment -or $uri.Port -ne 443) {
        throw 'Webhook origin rejected.'
    }
    $a = $Report.Assessment
    $day = ([datetime]$Report.EndUtc).ToUniversalTime().ToString('yyyy-MM-dd')
    $gaps = @($Report.Gaps ?? $a.Missing ?? @())
    $signature = ($gaps | Sort-Object -Unique) -join "|"
    $key = "$day/$($Report.Target)/$($Report.Runtime)/$($a.Health)/$signature"
    if ((Test-Path -LiteralPath $StatePath) -and (Read-SHIRPrivateFile $StatePath 64KB).Trim() -eq $key) { return 'Duplicate' }
    $card = @{
        type    = 'AdaptiveCard'
        version = '1.4'
        body    = @(
            @{
                type   = 'TextBlock'
                weight = 'Bolder'
                text   = "SHIR $($Report.Runtime) - $($a.Health)"
            }
            @{
                type = 'TextBlock'
                wrap = $true
                text = "$day UTC | Critical $($a.Critical.Count) | Warnings $($a.Warnings.Count) | Gaps $($gaps.Count)"
            }
        )
    }
    $payload = @{
        type        = 'message'
        attachments = @(@{
                contentType = 'application/vnd.microsoft.card.adaptive'
                content     = $card
            })
    }
    if ($PSCmdlet.ShouldProcess($AllowedHost, 'Post SHIR digest')) {
        try {
            $request = @{
                Method = 'Post'
                Uri = $uri
                Body = $payload | ConvertTo-Json -Depth 10
                ContentType = 'application/json'
                MaximumRedirection = 0
                TimeoutSec = 20
                Verbose = $false
                ErrorAction = 'Stop'
            }
            $null = Invoke-RestMethod @request
        }
        catch { throw 'Webhook delivery failed.' }
        Write-SHIRPrivateFile $StatePath $key
        'Sent'
    }
}

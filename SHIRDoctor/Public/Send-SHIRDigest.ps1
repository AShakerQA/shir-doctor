function Send-SHIRDigest {
    <#
    .SYNOPSIS
    Post a minimal Adaptive Card once per UTC report day, health state and set of gaps.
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
    $end = ConvertTo-SHIRUtcDate $Report.EndUtc
    if ($null -eq $end) { throw 'A UTC report cutoff is required.' }
    $day = $end.ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture)
    $gaps = @($Report.Gaps ?? $a.Missing ?? @())
    # Keep all distinct receipts for the active day. JSON escapes delimiters
    # and newlines in identifiers and gap names. Honour pre-2.35.1 receipts.
    $unique = @($gaps | Sort-Object -Unique -Culture en-US)
    $identity = [ordered]@{Target=$Report.Target; Runtime=$Report.Runtime; Health=$a.Health; Gaps=$unique}
    $key = "$day/" + (ConvertTo-Json -InputObject $identity -Compress -Depth 3 -WarningAction Stop)
    $receipts = @()
    if (Test-Path -LiteralPath $StatePath) {
        $legacy = "$day/$($Report.Target)/$($Report.Runtime)/$($a.Health)/$(@($gaps | Sort-Object -Unique) -join '|')"
        $receipts = @((Read-SHIRPrivateFile $StatePath 64KB) -split '\r?\n' | Where-Object { $_.StartsWith("$day/", [StringComparison]::Ordinal) })
        if ($receipts -contains $key -or $receipts -contains $legacy) { return 'Duplicate' }
    }
    $receipts += $key
    $text = ($receipts -join [Environment]::NewLine) + [Environment]::NewLine
    if ([Text.Encoding]::UTF8.GetByteCount($text) -gt 64KB) { throw 'Daily digest receipt limit reached.' }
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
        Write-SHIRPrivateFile $StatePath $receipts
        'Sent'
    }
}

Describe 'Synthetic offline showcase' {
    It 'renders <view> with mapped stages and no dependency on an Azure login' -ForEach @(
        @{ View = 'Compact'; Options = @() }
        @{ View = 'Detailed'; Options = @('-View', 'Detailed') }
    ) {
        $example = Join-Path $PSScriptRoot '../examples/showcase.ps1'
        $path = Join-Path $TestDrive "$View.html"
        $log = & pwsh -NoProfile -NonInteractive -File $example -Path $path @Options 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 0 -Because $log

        $html = Get-Content -LiteralPath $path -Raw
        $html | Should -Match "$View view"
        $html | Should -Match 'demo-shir-west'
        $html | Should -Match 'SHIR005'
        $html | Should -Match '6\.40 GB'
        $html | Should -Match '12\.80 GB'
        $html | Should -Match 'Delivery'
        $html | Should -Match 'Archive'
        $html | Should -Not -Match '<script|<iframe|<img|https?://'
        foreach ($batch in 2, 8, 14, 20) { $html | Should -Match "batch-$batch\b" }
        if ($View -eq 'Detailed') { $html | Should -Match '<details open' }
        else { $html | Should -Not -Match '<details open' }
    }
}

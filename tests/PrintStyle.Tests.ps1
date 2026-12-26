Describe 'Standalone report print styles' {
    BeforeAll {
        $report = @{
            Runtime = 'worker<script>'
            Complete = $true
            Hours = 24
            EndUtc = [datetime]::UtcNow
            Assessment = @{Health = 'Healthy'; Summary = @()}
            Nodes = @(@{Name = 'worker-01'; Status = 'Online'})
        }
        Export-SHIRReport $report "$TestDrive/default.html" Html
    }

    It 'keeps the plain print style by default' {
        Export-SHIRReport $report "$TestDrive/plain.html" Html -PrintStyle Plain
        $default = Get-Content "$TestDrive/default.html" -Raw
        $default | Should -BeExactly (Get-Content "$TestDrive/plain.html" -Raw)
        $default | Should -Not -Match 'print-color-adjust'
    }

    It 'keeps the aggregate summary when redaction is requested' {
        $path = "$TestDrive/summary.html"
        Export-SHIRReport $report $path Html -RedactIdentifiers -View Detailed -PrintStyle Branded
        $html = Get-Content $path -Raw
        $html | Should -Match 'SHIRDoctor aggregate summary'
        $html | Should -Not -Match 'worker|<style'
    }

    It 'changes only print CSS for a branded <View> report' -ForEach @(
        @{View = 'Compact'}
        @{View = 'Detailed'}
    ) {
        Export-SHIRReport $report "$TestDrive/$View.html" Html -View $View
        Export-SHIRReport $report "$TestDrive/$View-brand.html" Html -View $View -PrintStyle Branded
        $plain = Get-Content "$TestDrive/$View.html" -Raw
        $branded = Get-Content "$TestDrive/$View-brand.html" -Raw
        $branded | Should -Match 'print-color-adjust:\s*exact'
        $branded | Should -Match 'worker&lt;script&gt;'
        $branded | Should -Not -Match '<script|<iframe|@import|url\('
        $print = '(?s)@media print\s*\{.*?(?=</style>)'
        ($branded -replace $print) | Should -BeExactly ($plain -replace $print)
    }

    It 'rejects arbitrary styles before writing a file' {
        $path = "$TestDrive/invalid.html"
        { Export-SHIRReport $report $path Html -PrintStyle 'Branded</style>' } | Should -Throw
        $path | Should -Not -Exist
    }
}

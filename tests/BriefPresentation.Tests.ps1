Describe 'Daily brief presentation' {
    InModuleScope SHIRDoctor {
        It 'retains lower ranked items while keeping three priorities visible in compact HTML and email' {
            $report = @{
                Assessment = @{Critical = @('Host offline'); Warnings = @('Load', 'Extra')}
                PolicyResults = @([pscustomobject]@{State='Breach'})
                TransferAnomalies = @(@{Metric='Bytes'})
                Brief = @{Confidence='Incomplete'; Comparison='Unavailable'; Resolved=@('SHIR005')}
            }
            $html = (Format-SHIRAttention $report $false) -join ''
            $visible, $remaining = $html -split '<details>'
            $visible | Should -Match 'Host offline.*Monitoring policy breached.*Load'
            $visible | Should -Not -Match 'Extra|Unusual transfer|SHIR005'
            $remaining | Should -Match 'More findings \(2\).*Extra.*Unusual transfer'
            ((Format-SHIRAttention $report $true) -join '') | Should -Match '<details open>'
            $email = (Format-SHIREmailReview $report) -join ''
            $email | Should -Match 'Incomplete.*Host offline.*Monitoring policy breached.*Load.*Showing 3 of 5'
            $email | Should -Not -Match 'Extra|Unusual transfer|SHIR005'
        }

        It 'escapes imported changes and never treats a comparison as proof of recovery' {
            $brief = @{
                Confidence='<img>'; Comparison='Comparable'; Changes=@('<a href=x>','Peak queue +1')
                New=@('SHIR005'); Recurring=@('<script>'); Resolved=@('ADF001')
            }
            $report = @{Brief=$brief}
            foreach ($text in @((Format-SHIRAttention $report $false) -join ''; (Format-SHIREmailReview $report) -join '')) {
                $text | Should -Match '&lt;img&gt;.*New.*SHIR005.*Recurring.*&lt;script&gt;.*Resolved.*ADF001'
                $text | Should -Match 'Confirm recovery separately.*&lt;a href=x&gt;.*Peak queue'
                $text | Should -Not -Match '<img>|<a |<script>'
            }
            (Format-SHIRBriefHtml @{Comparison='Comparable'; Confidence='Complete'}) -join '' | Should -Match 'No comparable rules'
        }
    }
}

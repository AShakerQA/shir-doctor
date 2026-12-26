function Format-SHIREvidenceSection($Report, $Detailed) {
    if ($Report.CollectionErrors) {
        Format-SHIRTable 'Collection issues' $Report.CollectionErrors ([ordered]@{
                Metric = 'Signal'
                Code   = 'Reason'
            })
    }
    if ($Report.PolicyResults) {
        Format-SHIRTable 'Monitoring policy' $Report.PolicyResults ([ordered]@{
                Rule     = 'Check'
                Limit    = 'Limit'
                Observed = 'Observed'
                State    = 'Outcome'
            })
    }
    if ($Report.Fleet) {
        Format-SHIRTable 'Fleet comparison (primary first)' $Report.Fleet ([ordered]@{
                Target       = 'Group / factory / runtime'
                Health       = 'Health'
                Status       = 'Evidence'
                Online       = 'Online'
                Availability = 'Observed %'
                PeakQueue    = 'Peak queue'
                VMCPU        = 'VM peak %'
                Copies       = 'Successful copies'
                Bytes        = 'Written'
                Runs         = 'Factory runs'
                Failed       = 'Factory failures'
            })
        '<p>Factory totals repeat across runtimes. Gate and detailed checks apply to the primary runtime.</p>'
    }
    if ($Report.Audit) {
        Format-SHIRTable 'Monitoring audit (advisory)' $Report.Audit ([ordered]@{
                Check  = 'Check'
                State  = 'State'
                Detail = 'Evidence'
            })
    }
    if ($Report.Coverage) {
        Format-SHIRDisclosure 'Signal coverage and next checks' $Detailed
        Format-SHIRTable 'Evidence coverage' $Report.Coverage ([ordered]@{
                Signal    = 'Signal'
                State     = 'Evidence'
                Purpose   = 'Purpose'
                NextCheck = 'Next check'
            })
        '</details>'
    }
    if ($Report.Dependencies.Edges -or $Report.Dependencies.Errors) {
        Format-SHIRDisclosure 'Factory dependency map' $Detailed
        Format-SHIRTable 'Factory references' $Report.Dependencies.Edges ([ordered]@{
                Source   = 'From'
                Target   = 'References'
                Resolved = 'Static name'
            })
        foreach ($issue in $Report.Dependencies.Errors) { "<p>$(Format-SHIRCell $issue)</p>" }
        '</details>'
    }
    if ($Report.Timeline.Events -or $Report.Timeline.Errors) {
        Format-SHIRDisclosure 'Incident timeline' $Detailed
        Format-SHIRTable 'Observed events' $Report.Timeline.Events ([ordered]@{
                Utc     = 'UTC'
                Source  = 'Source'
                Event   = 'Event'
                Subject = 'Subject'
            })
        foreach ($issue in $Report.Timeline.Errors) { "<p>$(Format-SHIRCell $issue)</p>" }
        '</details>'
    }
}

function Format-SHIRHistorySection($Report, $Detailed) {
    if ($Report.Drift.Changes) {
        Format-SHIRTable 'Changes since previous UTC window' $Report.Drift.Changes ([ordered]@{
                Setting  = 'Observation'
                Previous = 'Previous'
                Current  = 'Current'
            })
    }
    if ($Report.Dashboard.Rows) {
        $board = $Report.Dashboard
        Format-SHIRTable 'Daily changes (absolute differences)' $board.Changes ([ordered]@{
                Metric  = 'Signal'
                Current = 'Current'
                Day     = 'vs previous day'
                Week    = 'vs previous week'
            })
        Format-SHIRDisclosure 'Daily evidence and hourly queue heatmap' $Detailed
        Format-SHIRTable 'Comparable windows' $board.Rows ([ordered]@{
                StartUtc     = 'UTC start'
                Available    = 'Snapshot'
                CPU          = 'VM CPU %'
                Availability = 'Observed availability %'
                Success      = 'Factory success %'
                GiB          = 'GiB written'
                Rate         = 'MiB/s'
            })
        ConvertTo-SHIRHeatmap $board.Rows
        if ($board.Recurring) {
            Format-SHIRTable 'Recurring findings' $board.Recurring ([ordered]@{
                    Name  = 'Rule'
                    Count = 'Windows'
                })
        }
        '</details>'
    }
    if ($Report.TransferAnomalies) {
        Format-SHIRTable 'Unusual daily copy medians' $Report.TransferAnomalies ([ordered]@{
                Pipeline  = 'Pipeline'
                Activity  = 'Activity'
                Role      = 'Role'
                Metric    = 'Metric'
                Days      = 'Days'
                Typical   = 'Typical'
                Current   = 'Current'
                Direction = 'Change'
            })
    }
    if ($Report.Outlook) {
        Format-SHIRTable 'Next day outlook (nominal 95% prediction interval)' $Report.Outlook ([ordered]@{
                Signal     = 'Signal'
                Days       = 'Days / 8'
                DailySlope = 'Change/day'
                Next       = 'Estimate'
                Low        = 'Lower'
                High       = 'Upper'
                State      = 'Assessment'
            })
    }
    if ($Report.Trends) {
        Format-SHIRTable 'Daily comparisons' $Report.Trends ([ordered]@{
                Name          = 'Metric'
                Current       = 'Current'
                Days          = 'Prior days'
                Baseline      = 'Mean'
                ChangePercent = 'Change %'
                Median        = 'Median'
                Outlier       = 'Outlier'
                State         = 'State'
            })
    }
}

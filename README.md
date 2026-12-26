# SHIRDoctor

Generate daily health reports for Azure Data Factory self-hosted integration runtimes (SHIR) with PowerShell 7.4+ or GitHub Actions. Check nodes, queues and telemetry quality alongside optional VM metrics, pipeline failures, copy throughput and capacity. Export HTML, Markdown or JSON without signing in to the VM.

[Accessibility](ACCESSIBILITY.md) · [Security](SECURITY.md) · [Code of conduct](CODE_OF_CONDUCT.md) · [Changelog](CHANGELOG.md)

## Choose how to run 2.30.1

- **GitHub Actions** — Start with [the daily workflow](examples/daily.yml). In another repository replace `uses: ./` with `uses: AShakerQA/shir-doctor@<full-reviewed-commit-sha>`. The action includes the module. No Marketplace listing or Gallery installation is required.
- **PowerShell from source** — Run the quick start below from the repository root.
- **PowerShell Gallery** — Once [SHIRDoctor 2.30.1](https://www.powershellgallery.com/packages/SHIRDoctor) is published, use the following commands instead of the relative import.

~~~powershell
Install-PSResource -Name SHIRDoctor -Version 2.30.1 -Repository PSGallery -Scope CurrentUser
Import-Module SHIRDoctor -RequiredVersion 2.30.1
~~~

Upgrading from 1.x? Existing health reports and configuration retain schema 1. Use `Invoke-SHIRDailyReport` for [schema 2](SHIRDoctor/daily.schema.json) and check both `Complete` and `Assessment.Health`. See the [changelog](CHANGELOG.md#2301).

## Daily report preview

Synthetic example of the optional Markdown summary for one pipeline with delivery and archive copies.

> **SHIRDoctor aggregate summary**
>
> - Health = Warning
> - Complete = False
> - OnlineNodes = 1
> - EvidenceGaps = 2
> - FactoryRuns = 1
> - FactoryFailures = 0
> - SuccessfulCopies = 2

Set `redact-identifiers: "true"` on the action or use `Export-SHIRReport $report ./summary.md Markdown -RedactIdentifiers` with a daily report. This selects an aggregate allowlist for HTML, Markdown and JSON. The action also shortens the job summary and rejects history in this mode. The reduced JSON has its own flat fields shown above, with the three pipeline counts included only when available. Keep the default detailed export for schema 2 consumers. Gate decisions still use the full in-memory report.

For a private Teams message, a separate step can pass `steps.daily.outputs.health` and `steps.daily.outputs.complete` to an approved request-triggered workflow. Treat missing outputs as a collection failure. See [security guidance](SECURITY.md).

## Daily GitHub Action rollout

1. Start with [daily.yml](examples/daily.yml) in an authorised private repository. Pin the external action to the reviewed 40-character commit. Use Report mode and workflow_dispatch first. The example schedules 07:15 UTC and leaves report retention to your workflow.
2. Set SHIR_ACTIVITY_ROLES to a JSON object such as `{"Export/Send":"Delivery","Export/Archive":"Archive"}`. Enable pipelines and map the VM. Verify a known run against ADF Studio. The job summary includes evidence gaps and observed reliability. The HTML contains the detailed timeline, recovery and overlap tables.
3. To compare additional targets set SHIR_FLEET_TARGETS. Use SHIR_OBJECTIVES for optional percentage targets. The example does not enable extra reads of definitions, Azure Activity Logs or audit settings.
4. For multi-day comparisons restore a trusted, private snapshot directory before the action and persist it afterwards. Set history-directory to that folder name. A new hosted runner starts without those snapshots. History switches to completed UTC days. Collect eight comparable windows before relying on the first forecast.
5. Consume `steps.daily.outputs.directory` in the same job. Reports stay on the runner. The GitHub job summary contains aggregate counts, findings and evidence gaps. The example does not upload report artifacts.

## Module layout and compatibility

Keep both `SHIRDoctor/Public` and `SHIRDoctor/Private` in source and in the package. The loader reads both. The manifest exports the public commands. Private helpers are readable implementation details and may change between releases. Never store secrets in either folder.

For a 2.x upgrade, run the new commit in Report mode first. Compare the same UTC interval, check `Complete` and the component states, then update your pinned SHA. Allow additional JSON fields in consumers of schema 2. Run `./verify.ps1` to test the action offline and check the packaged exports.

## Daily operations quick start

Use PowerShell 7.4+ with Az.Accounts, Az.DataFactory, Az.Monitor and Az.Compute on an authorised runner. Start with a sandbox. The scheduled example is inert in examples/. For the first dry run use only workflow_dispatch and mode Report. Authenticate through an approved federated identity with Azure PowerShell enabled. Keep the production report inside your private workflow.

~~~powershell
Import-Module ./SHIRDoctor/SHIRDoctor.psd1
$ctx = Get-AzContext
if (!$env:SUBSCRIPTION_ID -or $ctx.Subscription.Id -ne $env:SUBSCRIPTION_ID) { throw 'Unexpected subscription' }
$report = Invoke-SHIRDailyReport -ResourceGroupName rg-demo -DataFactoryName adf-demo -IntegrationRuntimeName ir-demo -VMName vm-demo -Context $ctx -IncludePipeline -IncludeCapacityAnalysis
Export-SHIRReport $report ./daily.html Html
Export-SHIRReport $report ./daily.json Json
Export-SHIRReport $report ./daily.md Markdown
~~~

### Daily output contract

Invoke-SHIRDailyReport produces schema 2. Validate daily.json with SHIRDoctor/daily.schema.json. The input configuration and Invoke-SHIRHealthReport remain schema 1. Read fields by name and accept additive fields. For consumers of a Python envelope, Assessment, VM and Nodes now live directly on the daily report alongside Pipeline and Guest. The raw Azure context is never part of the report.

| Question | Field |
| --- | --- |
| What ran? | ModuleVersion, Target, Runtime, Requested, StartUtc and EndUtc |
| Is a fault known? | Assessment.Health, Critical and Warnings |
| Is required evidence complete? | Complete and Gaps |
| Are readings suspicious? | Assessment.Cautions and Summary |
| Did factory jobs fail? | Pipeline.FactoryFailures and FailuresByPipeline |
| Can we attribute transfers? | Pipeline.Copies, RunsInspected and Incomplete |
| Which totals were reported? | Pipeline.TransferTotals includes observed counts for file and byte fields |
| Are we constrained? | Optional Capacity and Trends |

Complete refers to required observations and requested queries. A complete report can contain a critical fault. Optional fields can still be missing. A null source with Requested set to false means it was skipped. A failed requested query adds a gap. Empty arrays represent no returned entries. Never treat absent counters as zeros. Test-SHIRGate evaluates operational severity and required evidence, not business delivery or individual pipeline outcomes.

For rollout, compare a known successful and failed copy with ADF Studio, verify monitoring identity and workspace scope, then simulate incomplete access in a sandbox. Validate totals against a fixed UTC window. Check both report and gate modes before enabling a schedule. The module neither remediates a VM nor changes Windows group membership.

Install Az.Accounts, Az.DataFactory and Az.Monitor from your approved source. Add Az.Compute for optional VM reads. Authenticate separately with Connect-AzAccount or an existing federated or managed identity session. Verify the selected subscription before running.

~~~powershell
Import-Module ./SHIRDoctor/SHIRDoctor.psd1
$context = Get-AzContext
Get-SHIRInventory -ResourceGroupName rg-demo -Context $context
$report = Invoke-SHIRHealthReport rg-demo adf-demo ir-demo -VMName vm-demo -Context $context
$report.Assessment
Export-SHIRReport $report ./health.json
Export-SHIRReport $report ./health.md Markdown
~~~

One-minute runtime averages cover the last 24 hours by default. Memory is in bytes and pickup delay in seconds. Node job counts and VM power are current snapshots. Specify VMResourceGroup for a VM in another group. Missing snapshots or less than 95% sample coverage, including VM CPU and I/O samples when a VM is supplied, flag incomplete data. Zero or negative runtime available-memory readings trigger a warning and mark telemetry as unverified: the reading may indicate pressure or a reporting problem. The default gate fails on missing evidence. Use strict telemetry to reject caution-only data. Known critical findings and warnings take precedence over Unknown.

CPUWarning (85 percent) applies to peak runtime CPU; VMCPUWarning (85 percent) separately applies to peak VM platform CPU when a VM is supplied. QueueWarning (10 tasks) applies to peak queue depth. Set either CPU threshold independently; fleet targets may include VMCPUWarning and the composite action accepts vm-cpu-warning. These are review cues, not sizing recommendations. A constant CPU value can also indicate suspect data, but the default assessment does not establish whether a constant value is genuine.

Run ./verify.ps1 from the repository root with Pester 5.7.1 and PSScriptAnalyzer 1.24.0. Offline tests use synthetic fixtures. CI checks the manifest, changelog, static analysis, 95% command coverage and packaged module import. Packaging writes dist/SHIRDoctor. The [Publish SHIRDoctor workflow](.github/workflows/publish.yml) runs manually on `main`. For 2.30.1 enter `2.30.1` in `expected_version`. The workflow verifies and publishes the package to PowerShell Gallery. A GitHub release and optional Marketplace listing are separate steps.

## Get-SHIRPipelinePerformance

Query factory runs updated in a UTC window. FactoryRuns and FactoryFailures cover the whole factory, not only the specified runtime. Copy details are filtered by effective runtime; unattributed output is excluded and marks the result incomplete. Activity details are inspected for at most MaxRuns (default 100) most recently updated pipeline runs. WindowStart, WindowEnd, MaxRuns and RunsInspected expose that scope. Results flag truncated or inaccessible detail. A successful activity does not independently verify delivery at the destination.

Pipeline and activity queries can require additional Data Factory query-action permissions beyond Reader. Enable include-pipelines in the composite action to request transfer evidence.

## Get-SHIRBottleneck

Join CPU and memory observations to queue depth by UTC minute. Evidence counts describe concurrent symptoms. Current job saturation is reported separately. Pass memory thresholds in bytes.

## Compare-SHIRBaseline

Supply 7 or 30 previous daily report objects for the same target. Compares daily means to the arithmetic mean of complete prior days. Relative change is undefined for a zero baseline. Use a separate report directory per resource.

## Send-SHIRDigest

Use Export-SHIRReport -Format Html for standalone output. Send-SHIRDigest takes an explicit HTTPS Teams Workflows webhook and trusted host name. Store the URL as a SecureString and use a private persistent state file per target and channel. Run with one writer. Repeated successful sends for one UTC report date and health are suppressed. No automatic delivery is enabled.

## Invoke-SHIRFleetReport

Pass an array of hashtables with Environment, Context, SubscriptionId, ResourceGroupName, DataFactoryName, IntegrationRuntimeName and optional VMName / VMResourceGroup / VMCPUWarning. Each supplied Az context must match its subscription. ThrottleLimit defaults to 1, up to 8. Results include per-environment peak queue depth and status for comparison. Use ConvertTo-Json -Depth 16 on the combined output.

## Test-SHIRConfiguration

Audit direct factory-scoped metric alert candidates, enabled diagnostic logs, online node redundancy and version drift against an optional ExpectedVersion. Subscription-wide read visibility affects alert discovery. Review rule dimensions and action routing separately. An enabled rule does not prove delivery.

## Test-SHIRGate

See examples for opt-in scheduled GitHub Actions and Azure DevOps jobs. Provide an approved runner with Az modules, a federated identity scoped to the scheduled repository branch, and read access. Verify context propagation between steps. The composite action writes a Markdown job summary. FailOn Warning includes critical findings. Missing evidence fails by default. No production schedule is installed.

## Export-SHIREvidence

Create a minimal JSON support bundle from one report and optional UTC deployment timestamps. Compare 30-minute windows either side of each deployment (correlation only). Supply metrics from the same target and period. Configure CPUWarning and MemoryFloor for the built-in rules. Raw names, payloads and logs are excluded. Review operational statistics before sharing.

## Import-SHIRConfiguration

Load schema 1 from examples/health.json. Pass the resulting hashtable to Invoke-SHIRHealthReport with splatting and a separately authenticated Context. Unknown keys are rejected. Use PowerShell 7.4 or newer. During upgrades regenerate pre-0.4 daily snapshots lacking Target. Keep outputs in separate folders per target and restrict report access.

### Verification and rollout

The compatibility review used Az.Accounts 5.5.5, Az.DataFactory 1.20.2, Az.Monitor 8.1.0 and Az.Compute 11.12.0. Limited live tests covered runtime and VM reads and successful copy activities; failed-copy and incomplete-detail scenarios still require live validation. Run examples/benchmark.ps1 for a synthetic 7,200-observation smoke benchmark. Use `pwsh -NoProfile -File ./examples/factory-benchmark.ps1 -Runs 5000` in a fresh process for synthetic delivery and archive pairs. It measures local processing, export time, output size and peak process working set. Azure round trips are excluded. Azure SDK calls use their provider timeouts and paging. The adapter retries recognized throttling and transient HTTP responses up to three total attempts. Bound total execution with a runner deadline.

Before enabling a schedule, compare a known sandbox runtime against ADF Studio and Azure Monitor for the same UTC window. Confirm the identity can read node status and metrics, check the job summary with an intentionally missing VM, and validate webhook delivery only in an authorised test channel. Leave continuous alerts enabled.

Full JSON and HTML exports are intended for trusted module objects only. Use Export-SHIREvidence for a reduced support bundle. A daily report does not capture historical concurrency. Use the separate pipeline and incident commands for deeper investigation.

VM IO totals cover observed minute samples for disk reads, writes, inbound and outbound traffic. These are host byte counts, not guest free space or network capacity. The default health gate treats low sample coverage as incomplete.

### Evidence rules from 1.1.1

Health queries use complete UTC minutes in [start, end). Identical duplicates count once, conflicting duplicates invalidate their minute, and missing values never count as zero. A 24-hour report needs 1,368 distinct valid minutes per required metric. Invalid memory is excluded from statistics and remains a warning. Legacy summaries without verified minute coverage cannot establish a baseline. VM queries preserve successful signals when a separate read fails. RunsInspected counts successful detail requests, including empty results. RunsFailedToInspect counts inaccessible runs and RunsNotSelected counts runs beyond MaxRuns.

VM CPU summaries include the mean, peak and nearest-rank P95 of observed minute averages. AvailableMemory on the VM is a separate optional Azure metric in bytes. Check Samples before using it. Its absence does not block the default gate. Named I/O series use a batch request with independent retries for missing counters. Assessment.Cautions flags constant runtime CPU over 60 or more minutes and disagreement with a lower VM peak. These are investigation hints, not proof of a permissions issue.

Factory outcome counts and duration statistics use runs updated in the window. SuccessPercent is succeeded divided by succeeded plus failed. Cancelled and active runs are listed separately. SuccessfulCopyBytes sums only reported writes attributed to the selected runtime. WeightedBytesPerSecond divides reported bytes by summed positive copy durations for the same successful activities. Overlapping jobs can run concurrently, so this is not link utilisation. Missing measurements remain null. The five longest runs and slowest attributed copies are included.

### Optional guest monitoring

Run `Get-SHIRGuestHealth rg-demo vm-demo` to inspect Azure Monitor Agent extension provisioning via Az.Compute. Add `-WorkspaceId $workspaceGuid` with Az.OperationalInsights and workspace query access to read existing Perf and InsightsMetrics series. The two sources are shown separately. QueryFailed may indicate a missing table, unavailable cmdlet or denied query. NoData means the query returned no matching rows. Neither proves a permissions fault. Extension presence alone does not establish data collection. Queries can incur workspace costs. No agents, rules or permissions are changed. Guest counters report minimum MB by volume or memory signal and distinct observed minutes.

### Daily collection

~~~powershell
$report = Invoke-SHIRDailyReport rg-demo adf-demo ir-demo -VMName vm-demo -IncludePipeline
Export-SHIRReport $report ./daily.json
Test-SHIRGate $report
~~~

VMName enables VM reads. Specify VMResourceGroup for a separate group. Add -IncludeGuestMetrics with -WorkspaceId for guest counters. EndUtc defaults to the latest complete minute boundary. Assessment.Health describes runtime and VM conditions. Complete and Gaps cover all requested evidence, including pipeline truncation. Test-SHIRGate rejects gaps unless -AllowPartial is explicit. Factory failures are reported separately from runtime severity.

Use `Export-SHIRReport $report ./daily.html Html` for a standalone report with no external assets or scripts. It may contain resource and pipeline names. Keep reports in an approved private location.

### Consuming the composite action

For another repository, replace the local action in examples/daily.yml with `AShakerQA/shir-doctor@<reviewed-commit-sha>`. No Python or separate Gallery installation is needed. The action loads its bundled module. Report mode produces evidence even when the assessment fails. Invalid settings, authentication mismatch and file failures still fail the job. Gate mode (default) enforces Test-SHIRGate after export. Outputs are directory, health and complete. Files default to a fresh temporary directory. Use output-directory for a new simple folder name in the workspace. The action does not upload files. Restrict access and retention if you archive them, especially on self-hosted runners.

### Historical trends

Pass previously saved daily JSON reports (deserialised objects) via -History and optionally -BaselineDays 30 to Invoke-SHIRDailyReport. Alternatively use `Get-SHIRTrend $today $history -Days 7`. Supply 24-hour reports with matching UTC end times, factory and runtime. Set -EndUtc explicitly to prevent schedule jitter. VM CPU comparisons additionally require the same VM and group. Incomplete pipeline results cannot form a transfer baseline. Changes are relative to the arithmetic mean of prior daily values. No historical data is uploaded or retained automatically.

### Capacity

Use -IncludeCapacityAnalysis or the include-capacity action input. The collector reuses the same runtime observations. Five consecutive minutes with queued work and CPU at the warning threshold or memory below 1 GiB trigger a review. Missing minutes break streaks. Flat CPU, invalid values or insufficient aligned coverage prevent sizing conclusions. Slot availability is a snapshot of online nodes only. Review failover when only one node is online. This analysis does not change infrastructure.

CollectionErrors, Guest.QueryErrors and Pipeline.InspectionErrors expose fixed categories when the Azure client provides a status code. AccessDenied describes the attempted Azure query only. It provides no evidence about the Windows service account. CollectionFailed means the cause could not be categorised. Raw exception messages are excluded from these fields.

## Component health

Daily reports separate node status, VM power, core telemetry confidence, guest observations and factory outcomes. Observed guest counters do not imply safe free space. To warn on low minimums use `-IncludeGuestMetrics -GuestMemoryFloorMB 512 -GuestDiskFloorMB 2048 -GuestVolumes C:,D:` with the workspace and VM. Zero disables each threshold. The action equivalents are guest-memory-floor-mb, guest-disk-floor-mb and guest-volumes (C:,D:). Use fail-on Warning to block warnings. Missing selected drive coverage creates a gap. Use Test-SHIRGate -StrictTelemetry or strict-telemetry: "true" in Gate mode to reject caution-only data. Flat CPU is excluded from new trend inputs.

## Test-SHIRPrerequisite

Run `Test-SHIRPrerequisite rg-demo adf-demo ir-demo -SubscriptionId $env:SUBSCRIPTION_ID -VMName vm-demo -IncludePipeline` after login. Add -WorkspaceId for guest reads. This queries an hour of metrics, factory runs updated in that hour and at most one run for activity access. Ready describes evidence collection only. NoRecentRun means activity permissions remain untested. Review Checks and Gaps for partial access. Optional fallback source failures can coexist with sufficient observations. Dependency versions are the highest installed versions discovered locally.

## Local Windows checks

On the authorised SHIR host run `$local = Test-SHIRHost -Hours 24` and inspect `$local.Signals`. This optional command runs separately from the cloud action. Counter samples reflect the caller only. Direct membership in Performance Monitor Users does not determine effective permissions. Localised counter names, access restrictions or missing commands can produce Unavailable. NoData means the probe returned nothing. RuntimeErrors groups up to 100 recent errors by ID without messages. Keep machine and account details private. The command neither switches identities nor modifies services.

## Delivery and archive

Supply `-IncludePipeline -ActivityRoles @{'Export/Send'='Delivery';Save='Archive'}` or action input `activity-roles: '{"Export/Send":"Delivery","Save":"Archive"}'` with include-pipelines enabled. Use exact names. Pipeline/activity overrides activity alone. Roles are Delivery, Archive, Staging or Backup. Unmatched copies are Unclassified. Pipeline.RoleTotals covers successful attributed writes, including repeated payloads. Never infer unique business deliveries from equal sizes.

Pipeline.RunBreakdowns shows all observed factory activities for inspected runs, including other runtimes. CoveredSeconds merges overlapping intervals within the run. UnobservedSeconds may include unavailable activities or orchestration time. An unfinished run has no elapsed split. Treat run IDs and activity names as private.

## Reading the offline dashboard

Hourly bins start at the requested UTC window boundary. Each chart uses its own vertical scale. Inspect the expandable table for partial hours and rejected readings in the runtime summary. Activity bars compare lengths within one run and may overlap in time. Rendering requires no script, CDN, network or external analytics.

## Private history storage

Use a dedicated, restricted directory per target outside version control. Save-SHIRHistory writes a schema-checked daily report by UTC cutoff without overwriting. Import-SHIRHistory reads 7 or 30 preceding matching cutoffs. The action accepts history-directory (existing simple workspace folder) and baseline-days. This selects the last completed UTC day and writes one snapshot. The action exports reports before saving history. Reruns retain the first valid snapshot for that target and cutoff. Use a fresh output directory. Daily comparisons require the same recorded node limits, VM and thresholds. Older snapshots without a comparison profile need a fresh baseline. MaxRuns defaults to 100 and allows up to 5000 sequential inspections. Higher values increase API calls and time. CollectionMilliseconds excludes exports. Restore trusted snapshots before the job and retain them privately afterwards. No remote retention or deletion is implicit. Restrict access because full reports contain identifiers.

Outlier compares verified measurements with the median in either direction. The change must reach ChangePercent and exceed three scaled median absolute deviations. A zero MAD still requires a nonzero change. Insufficient history returns null. This advisory does not determine severity.

## Per-node workload

Use -IncludeNodeWorkload or include-node-workload for two additional Azure Monitor reads per registered node. Optional -NodeVMMap @{worker='vm01'} or node-vm-map JSON adds VM reads in the same subscription and configured VM group. Use exact registered names. The mapping enables node collection. Missing job counts or no running jobs leave the instantaneous job share undefined. This is not historical load balancing. Node metrics supplement the primary runtime assessment and are excluded from sizing when unverified.

## Diagnostic rules

Daily Findings and Get-SHIRFinding include a stable RuleId, severity, evidence, title and next check. No findings confirm a root cause or change the gate. SHIR001–006 cover flat CPU, invalid memory, a single-node VM discrepancy, redundancy, queued pressure and version drift. VM001–002 flag configured guest limits. ADF001 defaults to 5% failed among successful and failed factory runs. Re-evaluate with -FailurePercent to customise. ADF002 compares weighted write rates. DATA001 reports missing evidence and OPS001 points to critical health observations.

## Capacity planning

- IncludeCapacityAnalysis produces Plan for today and 7 or 30 matching previous daily windows. Use the same thresholds and topology throughout. RecurringPressure means pressure in two or more windows. Absence of pressure is not evidence that downsizing is safe.
- SlotsAfterLargestLoss subtracts all current jobs from online limits after removing the largest online limit. This arithmetic does not verify connectivity, job migration or actual failover.
- Optional `-CostScenario @{CurrentHourlyRate=0.4;AlternativeHourlyRate=0.32;Currency='GBP';MonthlyHours=730}` or action cost-scenario JSON models supplied whole-deployment hourly rates only. These are fictional inputs. No price lookup, SKU recommendation, billing access or infrastructure changes occur. Include all relevant charges in both rates before comparing.

## Failure diagnostics

Pipeline.FailureDiagnostics groups failed activity observations across inspected factory runs, including other runtimes and recovered failures. Occurrences counts activities. The last observed successful pipeline completion can be later than the failure. Hints use error codes and messages locally and export only a category and suggested check alongside identifiers and counts. A failed run without visible failed activities remains in the factory failure counts. Confirm causes in ADF Studio.

## Transfer journeys

For one delivery and one archive per run, map both activity names to Delivery and Archive. Pipeline.Journeys groups attributed stages within each run. BothSucceeded describes observed activity outcomes only. CombinedBytes sums both writes. Repeated roles, loops or retries are ambiguous. ArchiveNotObserved means a completed run with no matching archive in the inspected scope. Check the mapping, window and runtime before treating it as missing. For delivery-only workflows ignore the archive column. No files are opened or matched by size.

## Daily service levels

With include-pipelines enabled, pass pipeline-schedule as a JSON array such as
`[{"name":"Export","expectedRuns":1,"deadlineUtc":"07:00","maximumDurationMinutes":30,"minimumFilesWritten":1}]`.
Use these exact keys. The action selects the previous completed UTC day. In PowerShell pass -PipelineSchedule with an array of hashtables and -EndUtc at midnight UTC.

Expected runs are a minimum count of factory runs updated in the window. Missing means fewer updates than expected. Check ADF trigger history before diagnosing a missed start, especially for runs crossing midnight. Deadline and duration apply per run. File minimums require observed Delivery roles on this runtime. Incomplete observations produce Unknown. Results are advisory.

## Observed availability

Availability uses one-minute averages of AvailableNodeNumber. ObservedPercent counts minutes averaging at least one node divided by those minutes plus zero-node minutes. Fractional averages below one are mixed. Gaps and invalid readings are unobserved. Both interrupt a zero streak and are excluded from the percentage. Period ends are exclusive. These observations cannot establish exact uptime or successful file delivery.

## Read-only monitoring audit

Audit is off by default. Set include-audit to true or pass -IncludeAudit. For one factory, also set `factory-group-alerts-only: "true"` or pass `-FactoryGroupAlertsOnly` to restrict metric alert discovery to its supplied resource group. This skips rules stored in other groups and cannot be combined with fleet targets. Without that filter, discovery uses subscription visibility. Get-SHIRAudit reads factory diagnostic settings and visible metric alert rules. With a primary VM it also reads size, extensions and data collection rule associations. Grant only approved read access. Unknown includes denied or unavailable reads and skipped evidence. Review indicates a check did not find the expected signal. Counts describe online nodes, distinct versions, enabled diagnostic settings, provisioned agents and linked rules. Alert matches require a directly scoped enabled rule, matching metric and visible action group reference. Confirm dimensions, group status, destinations and actual notification delivery separately. Audit rows are advisory.

## VM pressure during copies

Request pipelines and a primary VM to populate CopyWindows. The activity interval includes queue time. Each overlapping minute uses paired VM CPU and available memory averages. Missing pairs or times leave Signal unknown. The report uses VMCPUWarning and a 1024 MiB memory floor. For custom comparisons pass an empty hashtable to Get-SHIRVMHealth -MinuteCache and reuse it with Get-SHIRCopyWindow -MemoryFloorMB. The cache stays out of exports. Shared VM load, overlapping work and sub-minute transfers limit attribution. Compare the daily throughput trend and inspect endpoints before drawing conclusions.

## Historical dashboard

Enable history to compare the current UTC window with 7 or 30 earlier windows. Each row uses the same target, cutoff and comparison profile. Daily changes are absolute differences versus one and seven days earlier. CPU is VM average percentage, Availability is observed node percentage, Success is completed factory success percentage, GiB counts successful writes including archives, and Rate is weighted MiB/s. Empty cells indicate unavailable evidence. The queue heatmap prints each complete hourly mean. Recurring findings count distinct windows per rule.

## Monitoring policy

Pass [policy JSON](examples/policy.json) as the monitoring-policy action input or use -Policy (Get-Content ./examples/policy.json -Raw | ConvertFrom-Json -AsHashtable). Select only the integer thresholds needed. Enable the relevant VM, pipeline and guest collectors and specify guest-volumes for disk checks. The policy never adds Azure requests. Missing evidence yields Unknown and a gap. Gate mode rejects any policy breach even at Critical severity. Report mode remains advisory. Default health and findings stay independent.

Limits are inclusive. cpuWarningPercent checks peak VM CPU percent. Guest floors apply to observed minimum MiB and the lowest selected drive in GiB. Queue uses the longest attributed copy queue. Failure percent uses failed divided by successful plus failed factory runs. Node count is a snapshot.

## Factory references

Set include-dependencies to true or pass -IncludeDependencies to list factory pipelines, datasets, linked services and triggers. This requires definition reads. Keep the runner and reports private. The offline edge table traces named triggers, nested activities, child pipelines, datasets and explicit runtime references. It covers the factory, including other runtimes. Dynamic references are unresolved. Implicit defaults, custom activity properties and external consumers can be absent. An empty graph cannot prove a resource is unused.

## Transfer anomalies

With history and pipelines enabled the daily report compares successful copy medians per pipeline, activity and role. It needs at least seven matching prior days with complete activity inspection and values for the metric. Bytes, files written, copy seconds, KB/s and queue seconds are flagged for changes of at least 20% exceeding three scaled median absolute deviations. A nonzero change from a constant zero baseline qualifies. Missing activity days are excluded. No flags can also mean insufficient history.

## Next-day load outlook

Enable history and include-capacity. Each signal requires eight consecutive matching daily windows including today. A linear fit predicts one day ahead with a nominal 95% prediction interval (Student t, six residual degrees of freedom), bounded to physical ranges. The model assumes independent, normally distributed errors and a steady trend. Seasonality and workload changes can invalidate it. Review flags a central forecast at or above the configured VM CPU or queue warning. Writes include archives. No extrapolated exhaustion date or sizing advice is inferred from job snapshots.

## Incident timeline

The daily timeline sorts zero-node observations, high VM CPU minutes and observed failed or cancelled factory runs and attributed copies by UTC. An interval ending may mean missing evidence. Enable include-activity-log or -IncludeActivityLog to add Azure Activity Log operation names for the factory and optional primary VM. Requires activity log read access. Each scope is capped at 200 records and hitting the cap marks evidence incomplete. Entries describe observations, not causation. No caller identities or raw event payloads are exported.

## Configuration differences

History enables Drift.Changes against the previous matching UTC cutoff, including when the topology changed. This compares visible node inventory, versions, job limits and primary VM mapping. With include-audit it compares known monitoring counts, direct alert candidates and VM size. Missing observations are skipped. An empty result does not certify unchanged configuration. Mapping changes may come from workflow inputs.

## Recovery evidence

Pipeline collection groups explicitly correlated factory reruns only when group IDs are exposed. Recovered requires an earlier observed failure followed by an explicitly latest successful run. The span includes waiting between observed runs. Attributed copies use retry numbers only if exposed by the provider. Missing metadata is counted separately. Identical names, output sizes or runs on different schedules never establish retries. Zero observed retries does not establish first-attempt success.

## Concurrent activity

Pipeline reports show peak observed overlapping copy intervals, the first peak and its pipelines, and total wall seconds with at least two observed copies. Queue depth and primary VM CPU are minute averages for the first peak. The sweep clips to the report window and excludes unfinished or untimed intervals. It includes activity queue time. Partial inspection can undercount overlap. These are activity intervals, not measured SHIR job slots.

## Window reliability

The daily scorecard shows observed good and total counts. Optional action input objectives accepts JSON such as `{"NodeAvailability":99.9,"FactorySuccess":99,"DeliverySuccess":99,"ServiceLevels":95}`. PowerShell accepts -Objectives with a hashtable. Each target is a percentage. Denominators are classified minutes, completed successful or failed factory runs, successful or failed Delivery copies, and assessed schedule rules. Cancellations and pending runs do not count as completed successes or failures. Missing data withholds the applicable verdict. Budget left is allowable failures minus observed failures in that window, in minutes or counts. Burn is observed divided by allowed failures, undefined for 100% targets. Targets are advisory and do not change Gate mode.

## Evidence coverage

The coverage table explains which questions the requested signals can answer. Skipped means optional collection was off. Missing includes no observations, including a quiet day without activities. Partial indicates limited coverage. Unreliable includes invalid or flat telemetry. These rows describe visibility and do not assert a root cause or override gate policy.

## Fleet dashboard

Keep the standard primary target. To add runtimes in the same subscription set fleet-targets to a JSON array, for example `[{"group":"rg-demo","factory":"factory-demo","runtime":"ir-secondary","vm":"worker02","vmGroup":"compute-demo"}]`. PowerShell accepts -FleetTargets with an array of hashtables. Up to nine other runtimes are read sequentially with the same context, UTC cutoff, CPU and queue limits, optional VM and pipeline settings and per-target inspection limit. Allow for the additional reads and runner time.

The comparison is advisory. Health, complete, gate and history analysis refer to the primary report. Inspect Fleet rows for individual collection status. Guest queries, audit, definition reads, activity logs, history, policy and mappings are primary-only. Runs and failures are factory-wide and repeat when runtimes share a factory. Never sum those columns. Cross-subscription reports require separate authenticated jobs.

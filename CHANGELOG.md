# Changelog

## 2.35.8

- Reject ambiguous evidence fields across JSON objects and dictionaries. Reconcile saved activity timing and node availability with source observations.
- Withhold ambiguous trends and untrusted metric signals across capacity, history, exports and health checks.
- Require queue breaches to agree with supplied parent runs and activity evidence while retaining independently observed breaches during partial collection.

## 2.35.7

- Resolve standalone fleet field names consistently across PowerShell and JSON. Reject ambiguous or unknown keys before reading a target.
- Reconcile copy identity, time bounds, replayed attempts and throughput before crediting deliveries or displaying totals. Preserve independently verified factory outcomes.
- Check conflicting telemetry, repeated VM measurements, hourly limits, pressure streaks and failover capacity before using saved reports for decisions.
- Align worker version, VM identity, agent status and guest threshold checks. Keep partial Activity Log coverage visible and display threshold readings without rounding across the limit.

Azure diagnostics remain read-only. Publication is manual.

## 2.35.6

- Reconcile worker identities, VM power states and repeated metric blocks before assessing health. Keep job snapshot conflicts visible even when the worker list is empty.
- Match activity names exactly in both PowerShell and the Action. Reject malformed option names, validate delivery roles and activity types against saved detail and preserve inspection errors in readiness checks.
- Use the same guest evidence for warnings, policy, coverage and the gate. Keep known low readings visible while withholding approval for missing or inconsistent observations.
- Check worker profiles, daily windows, pressure streaks and hourly statistics before using them in comparisons, forecasts and plans.
- Validate optional VM memory and worker summaries. Keep observed I/O and guest query failures visible after JSON import, preserve CPU precision and count each deployment minute once.

The 34 public commands, Action inputs and outputs, read-only Azure calls and manual publication process are unchanged.

## 2.35.5

- Check copy times against their parent runs and reconcile inspection counts and delivery totals before crediting transfers. Preserve independently verified factory outcomes and observed queue breaches.
- Use case-insensitive run IDs to break inspection ties, count replayed first attempts consistently and ignore unusable recovery group IDs.
- Keep unknown worker counts visible as missing, use possible online counts for minimum checks and include jobs on all workers in failover estimates. Withhold estimates when the job and status lists disagree.
- Check sample counts and summary statistics against the window and each other. Require compatible worker profiles for baseline comparisons.
- Require a boolean enabled flag and a visible action group reference when checking alert routing. Keep inspection errors visible after JSON import and withhold inconsistent daily VM labels in HTML.

The 34 public commands, Action inputs and outputs, read-only Azure calls and manual publication process are unchanged.

## 2.35.4

- Continue generating reports when a worker status is missing. Flag a breach if even all potentially online workers fall short of the configured minimum.
- Check worker identities and numeric job counts before reporting health, slot capacity or failover headroom. Read VM counters consistently from PowerShell objects and JSON imports.
- Withhold CPU policy approval when the reported average or P95 exceeds the peak. Keep measured peak breaches visible.
- Check imported run and copy times, apply the enclosing report cutoff when pipeline bounds are absent and reconcile schedule totals with observed runs. Exclude malformed runtime labels from copy attribution.
- Cross-check historical rates, write totals, copy durations and percentages against available detail. Keep queue readings in their UTC hours and leave unusable heatmap cells blank without interrupting HTML export.

The public commands, Action inputs and outputs, read-only Azure calls and manual publication process are unchanged.

## 2.35.3

- Keep measured CPU, memory and disk policy breaches visible during partial collection. Check numeric inputs, selected drive coverage and copy attribution before reporting a pass.
- Record requested policy thresholds in full daily reports. Check for missing or changed rules on import, validate VM identity and reconcile counters from a shared VM read.
- Reject run times at or beyond the reporting cutoff. Keep earlier work updated within the window. Reject ambiguous runtime labels during copy attribution.
- Exclude invalid historical readings from trends, forecasts and transfer comparisons. Verify pressure durations before counting planning windows.

The 34 public commands, Action inputs and outputs, read-only Azure calls and manual publication process are unchanged.

## 2.35.2

- Keep standalone health windows in UTC across runner time zones. Count online workers using ordinal, case-insensitive status labels.
- Preserve known queue breaches during partial collection. Require numeric factory counts and check pipeline bounds, mapped VM samples and node availability before approving reports.
- Reject factory updates outside the requested window. Count replayed activity attempts once, preserve distinct retries and withhold contradictory delivery evidence.
- Exclude unreliable historical pipeline totals after upgrades. Keep matching profiles across identifier casing changes and handle exact transfer and forecast thresholds.

## 2.35.1

- Keep zone-less UTC readings in the correct minute and day across runner time zones. Distinguish mixed node averages from observed zero minutes.
- Check distinct node identities, mapped workloads and declared gaps before approving a report. Preserve partial reports when inventory is unavailable.
- Reconcile duplicate factory runs before inspection. Withhold unsupported success, deadline and recovery conclusions. Report malformed timestamps without exposing their input.
- Evaluate warning thresholds before rounding. Compare CPU readings, capacity profiles and alert scopes only when the evidence is comparable.
- Keep the Action summary consistent with optional overlap outputs. Remember successful digest states for the active UTC day, including changes to the gap set.

The 34 public commands, schema 2, read-only Azure diagnostics and manual release process are retained.

## 2.35.0

Stabilise v2 with fewer duplicate primary VM reads and lower per-minute processing overhead. Add a [synthetic daily benchmark](examples/daily-benchmark.ps1), older snapshot checks, dashboard and email layout assertions, and a pinned checkout update. Azure permissions, schema 2, commands and manual publishing remain unchanged.

## 2.34.0

Compare recent [copy execution intervals](docs/reports.md#copy-execution-timeline) with queue and copy durations, overlaps and paired VM measurements in the offline dashboard. Add UTC bounds to copy windows and [seven optional Action outputs](docs/operations.md#action-outputs). Existing inputs, gate behaviour and Azure reads are unchanged.

## 2.33.0

Show three priority checks, evidence confidence and material changes in the [daily brief](docs/reports.md#daily-brief). Compare eligible findings only on consecutive, compatible days. Keep the remaining evidence in the dashboard and shorten the email and GitHub summary. The optional schema 2 field `Brief` leaves gates and aggregate exports unchanged.

## 2.32.1

Check daily health and policy results against the collected measurements, including guest counters and VM samples. Reject noncanonical health and policy labels. Keep Azure modules optional and show installation guidance for missing commands, including mapped VMs. Return an Unknown row if a parallel fleet worker cannot load the module.

Restrict direct script-module imports to the manifest command list. Verify both packaged entry points, test parallel fleet collection offline and require the release tag to match the manual Gallery dispatch commit.

## 2.32.0

Generate an optional [HTML email body](docs/operations.md#email-and-print) with `include-email-report: "true"` or `Export-SHIRReport -Format Email`. Choose `print-style: Branded` for colour in dashboard printouts. Defaults remain plain printing and no email file. Aggregate exports now reject hidden characters in health labels. No new Azure reads, permissions, mail delivery or schema changes.

## 2.31.0

Start with a compact HTML summary or expand the report with `html-view: Detailed` or `Export-SHIRReport -View Detailed`. Review grouped findings, delivery and archive writes, per-run VM readings and capacity in one offline report. Try the [synthetic example](examples/showcase.ps1) without an Azure account. Collection, gate decisions, redaction and schema 2 are unchanged.

## 2.30.3

Harden daily report inputs, Azure query limits, evidence checks and private file handling. Reject ambiguous resource selectors and mark incomplete pipeline inspection explicitly. Package only files in the module inventory.

## 2.30.2

Simplify daily reporting and dashboard rendering. Compare audit evidence before calculating drift. Tighten gate checks and split the quick start from the reference guides.

## 2.30.1

Harden report collection, module loading and local exports. Add optional aggregate-only reports and single-factory alert discovery in the factory resource group.

## 2.30.0

Summarise explicitly selected runtimes in one daily action with aligned windows, isolated failures and a private offline dashboard.

## 2.29.0

Report observed, unreliable, partial and skipped signals alongside their operational impact and next checks.

## 2.28.0

Add daily reliability denominators, optional targets and observed budget consumption without changing gate policy.

## 2.27.0

Show peak concurrent activity windows and matched queue and VM readings without treating copies as job slots.

## 2.26.0

Separate factory run groups from attributed activity retry evidence and explicitly report unknown attempts.

## 2.25.0

Show node inventory, VM mapping and monitoring differences across adjacent UTC windows.

## 2.24.0

Combine observed node interruptions, VM pressure, failed activities and optional scoped activity logs.

## 2.23.0

Add bounded next-day forecasts with prediction intervals for VM CPU, queue peaks and observed writes.

## 2.22.0

Compare pipeline and activity medians with prior matched days and suppress unreliable comparisons.

## 2.21.0

Add opt-in read-only dependency discovery with unresolved references and offline navigation.

## 2.20.0

Validate compatibility, large factory reporting, safe exports and accessibility. Add repository community files and offline performance checks.

## 2.19.0

Support validated opt-in policies for VM CPU, guest floors, queue duration, online nodes and factory failure percentage.

## 2.18.0

Add offline daily trends, day and week changes, recurring findings and an accessible queue heatmap.

## 2.17.0

Match copy activity intervals to VM CPU and available memory without additional Azure reads.

## 2.16.0

Add an optional monitoring audit for nodes, VM size, agent, collection rules, diagnostics, alert scopes and action groups.

## 2.15.0

Measure minute coverage, observed zero-node periods and uninterrupted zero-node duration.

## 2.14.0

Evaluate expected run updates, completion deadlines, duration and attributed write counts for completed UTC days.

## 2.13.0

Report explicitly paired delivery and archive outcomes with separate byte counts and ambiguity handling.

## 2.12.0

Group observed failures by pipeline and activity with safe categories, next checks and last observed success.

## 2.11.0

Preserve matching snapshots on action retries, isolate incompatible baselines and extend bounded inspection to 5000 runs.

## 2.10.0

Verify packaged exports, schemas and the action with offline Azure fixtures. Reject invalid activity roles before collection and match VM mappings irrespective of node name case.

## 2.9.0

Review sustained pressure across matched days, estimate single-node loss headroom and compare caller-supplied hourly costs.

## 2.8.0

Attach deterministic findings with rule IDs, evidence and next checks to daily reports and exports.

## 2.7.0

Add per-node runtime measurements, job distribution snapshots and explicit node-to-VM mapping.

## 2.6.0

Add opt-in daily snapshots, matched UTC history and median absolute deviation checks for verified observations.

## 2.5.0

Show runtime CPU, memory, queue history and factory timing with accessible charts and expandable evidence.

## 2.4.0

Classify explicitly mapped copy activities and measure overlapping activity intervals per factory run.

## 2.3.0

Add read-only local service, counter, group, agent, disk, uptime and event diagnostics with explicit identity boundaries.

## 2.2.0

Probe requested Azure reads and report sanitised dependency, access and evidence status before scheduling.

## 2.1.0

Add component assessments, strict telemetry gating and opt-in guest memory and named volume thresholds. Exclude flat CPU from trends.

## 2.0.1

Separate successful copy timings, include daily gaps in Teams notifications and preserve sanitised node failures. Improve HTML units and sample context.

## 2.0.0

Stabilise daily report schema 2, validate packaged output, enrich transfer summaries and enforce 95% command coverage.

## 1.9.0

Assess sustained queued pressure, job slot headroom and node redundancy without sizing from unreliable evidence.

## 1.8.0

Compare matched daily reports with 7 or 30 prior UTC windows, including VM and copy performance.

## 1.7.0

Expose daily reports, local output paths and independent reporting and enforcement modes in the composite action.

## 1.6.0

Render a standalone HTML report with operational status, evidence gaps and compact tables.

## 1.5.0

Collect runtime, mapped VM, optional pipeline and guest evidence in one minute-aligned report.

## 1.4.0

Discover Azure Monitor Agent and query optional workspace guest memory and disk series for a specific VM.

## 1.3.0

Summarise updated factory runs, outcomes, durations, failure groups and runtime copy statistics with explicit denominators.

## 1.2.0

Add average and P95 VM CPU, independent VM memory, batched I/O with fallback and flat CPU cautions.

## 1.1.1

Validate unique UTC minutes, retain partial VM evidence, isolate unverified baselines and account for unsuccessful activity reads.

## 1.1.0

- Handle Newtonsoft JSON output from Azure Data Factory copy activities.
- Flag zero or negative runtime available memory as unverified. The default health gate now fails when this evidence is unverified.
- Add a separate configurable VM CPU warning threshold and require sufficient VM CPU and I/O samples.
- Include the query window and inspected-run limits in pipeline performance results.
- Update the manual publishing workflow to verify the selected commit and manifest version.

## 1.0.0

Validated request schema, VM disk and network byte totals, compatibility checks and offline benchmark.

## 0.9.0

`Export-SHIREvidence` writes a JSON support bundle with aggregate findings and job slot totals. Supply deployment times to compare CPU, queue length and pickup delay in the 30 minutes before and after each deployment.

## 0.8.0

`Test-SHIRGate` checks reports against a Critical or Warning threshold and fails on missing evidence by default. Added a composite GitHub Action with a Markdown job summary and examples for GitHub Actions and Azure Pipelines.

## 0.7.0

`Test-SHIRConfiguration` checks online node redundancy, version drift, diagnostic logs and metric alert rules scoped directly to the factory. Alert delivery still needs separate verification.

## 0.6.0

`Invoke-SHIRFleetReport` checks each environment’s subscription context and returns its health and peak queue depth. Collection runs serially by default and supports up to eight parallel workers.

## 0.5.0

Added standalone HTML reports and opt-in Teams notifications with `Send-SHIRDigest`. The digest suppresses repeat notifications for the same target, runtime, UTC report date and health state after a successful send.

## 0.4.0

`Compare-SHIRBaseline` compares daily means with the previous 7 or 30 days for the same target and runtime. It distinguishes missing history from a zero baseline where relative change is undefined.

## 0.3.0

`Get-SHIRBottleneck` matches queue observations with high CPU or low memory at the same timestamp. It reports current node job saturation separately.

## 0.2.0

`Get-SHIRPipelinePerformance` counts failures across the factory and measures copies attributed to the selected runtime. It flags incomplete activity details when queries fail or the number of runs exceeds the limit.

## 0.1.0

Runtime inventory, live node and VM snapshots, historical telemetry, health rules and JSON/Markdown export.

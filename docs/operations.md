# Run the daily workflow

[SHIRDoctor](../README.md)

## Daily GitHub Action rollout

1. Start with [daily.yml](../examples/daily.yml) in an authorised private repository. Pin the external action to the reviewed 40-character commit. Use Report mode and workflow_dispatch first. The example schedules 07:15 UTC and leaves report retention to your workflow.
2. Set SHIR_ACTIVITY_ROLES to a JSON object such as `{"Export/Send":"Delivery","Export/Archive":"Archive"}`. Enable pipelines and map the VM. Verify a known run against ADF Studio. The job summary includes evidence gaps and observed reliability. Expand a run in the HTML to inspect its activity durations and VM observations.
3. To compare additional targets set SHIR_FLEET_TARGETS. Use SHIR_OBJECTIVES for optional percentage targets. The example does not enable extra reads of definitions, Azure Activity Logs or audit settings.
4. For multi-day comparisons restore a trusted, private snapshot directory before the action and persist it afterwards. Set history-directory to that folder name. A new hosted runner starts without those snapshots. History switches to completed UTC days. Collect eight comparable windows before relying on the first forecast.
5. Consume `steps.daily.outputs.directory` in the same job. Reports stay on the runner. The GitHub job summary starts with the [daily brief](reports.md#daily-brief). Expand Collected evidence for counts, rule IDs and gaps. The example does not upload report artifacts.

## Choose a report view

The default `html-view: Compact` keeps issues and key measurements visible. Set `html-view: Detailed` to open the [diagnostic sections](reports.md#reading-the-offline-dashboard) on load. Both views use the same Azure reads, permissions, gate and output directory. The choice has no effect on JSON, Markdown, the GitHub summary or aggregate exports.

## Email and print

To keep the dashboard and add a [static email body](email-preview.png), set these inputs under `with` in the daily step. Both options are independent.

~~~yaml
format: All
include-email-report: "true"
print-style: Branded
~~~

**Email** adds `shir-doctor-email.html` alongside any selected format. Even `format: All` leaves it off by default. The file summarises the primary runtime and includes up to three priorities by severity and five observed copy stages, failures first. Activity names and UTC start times help distinguish repeated stages. Counts include all observed stages. Full diagnostics stay in the dashboard.

Use a separate, approved mail step in the same job. Set its environment variable `REPORT_DIR` to `${{ steps.daily.outputs.directory }}`. For an existing Python `EmailMessage` with a plain-text body, add the HTML alternative before sending.

~~~python
import os
from pathlib import Path

directory = os.environ["REPORT_DIR"]
if not directory:
    raise ValueError("Missing report directory")
body = (Path(directory) / "shir-doctor-email.html").read_text(encoding="utf-8")
message.add_alternative(body, subtype="html")
~~~

SHIRDoctor writes the file locally. It needs no mail credentials or extra Azure permissions. Keep unredacted email internal or select [aggregate exports](#aggregate-exports). Test with your mail client before scheduling. The table layout uses inline styles and a solid navy fallback for clients that drop gradients. Clients can still change colours and spacing.

**Print** defaults to `Plain`. Choose `Branded` with `format: Html` or `All` to request the colour header and badges. Open `shir-doctor.html`, expand any details you need, then print or select **Save as PDF**. Check the preview and enable background graphics if colours are missing. Turn off browser headers and footers to keep local paths out of the PDF. The action creates no PDF file. Redacted HTML always uses the plain aggregate layout.

## Consuming the composite action

For another repository, replace the local action in examples/daily.yml with `AShakerQA/shir-doctor@<reviewed-commit-sha>`. No Python or separate Gallery installation is needed. The action loads its bundled module. Report mode produces evidence even when the assessment fails. Invalid settings, authentication mismatch and file failures still fail the job. Gate mode (default) enforces Test-SHIRGate after export. The original outputs are `directory`, `health` and `complete`. Files default to a fresh temporary directory. Use output-directory for a new simple folder name in the workspace. The action does not upload files. Restrict access and retention if you archive them, especially on self-hosted runners.

## Action outputs

Use the following optional `steps.daily.outputs` values for a primary runtime. The action omits these seven outputs when redaction is enabled. Check for an empty string before numeric conversion. A reported zero is a measured value. An absent output carries no measurement.

| Output | Meaning |
| --- | --- |
| `evidence-confidence` | Complete, Caution or Incomplete, independent of the severity |
| `policy-breaches` | Count of observed breaches when a policy was evaluated. Check `complete` for gaps and unknown results |
| `factory-failures` | Failed factory runs across runtimes |
| `successful-copies`, `failed-copies` | Observed activities attributed to this runtime |
| `peak-concurrent-copies`, `overlap-seconds` | Peak simultaneous activities and total time with two or more active copies, clipped to the report window |

Factory and copy outputs require complete pipeline collection. Overlap outputs also require at least one timed copy with no skipped intervals. Overlap time counts each instant once even when three activities overlap. The dashboard shows individual activity times, which can extend beyond the window.

## Reporting limits

Use exact Azure resource names. Each action JSON input accepts up to 64 KiB, eight levels and unique keys ignoring case. The PowerShell health configuration file also accepts up to 64 KiB. Use UTF-8.

| Evidence | Limit | When exceeded |
| --- | --- | --- |
| Factory runs updated in the window | 50,000 per runtime report | Factory totals unavailable |
| Activity details | 20,000 rows across up to `max-runs` selected runs | Inspection stops and the report marks a gap |
| Guest counters | 1,024 rows per source | The source is rejected |
| Dependency map | 32 activity levels and 10,000 edges | The map is partial |
| Pipeline schedule | 500 targets | The request fails before collection |
| Daily history | 16 MiB per snapshot and 64 MiB per import | The action fails |

Reduce the window or narrow collection when a limit is reached. For daily history, keep a full 24-hour window and reduce detail instead. A gate failure can still leave report files on the runner.

## Aggregate exports

Set `redact-identifiers: "true"` on the action or use `Export-SHIRReport $report ./summary.md Markdown -RedactIdentifiers` with a daily report. This selects the same aggregate allowlist for HTML, email, Markdown and JSON. The action also shortens the job summary and rejects history in this mode. The reduced JSON contains `Health`, `Complete`, `OnlineNodes` and `EvidenceGaps`. When pipeline evidence is available it also contains `FactoryRuns`, `FactoryFailures` and `SuccessfulCopies`. Leave redaction off for schema 2 consumers. Gate decisions still use the full in-memory report.

For a private Teams message, a separate step can pass `steps.daily.outputs.health` and `steps.daily.outputs.complete` to an approved request-triggered workflow. Treat missing outputs as a collection failure. See [security guidance](../SECURITY.md).

## Delivery and archive

Supply `-IncludePipeline -ActivityRoles @{'Export/Send'='Delivery';Save='Archive'}` or action input `activity-roles: '{"Export/Send":"Delivery","Save":"Archive"}'` with include-pipelines enabled. Names are case-sensitive in both PowerShell and the Action. An exact pipeline/activity match overrides the activity alone. For example, a mapping for `Export/Send` does not override `Send` when the actual pipeline is `export`. Do not use keys that differ only in case or contain control or formatting characters. Roles are Delivery, Archive, Staging or Backup. Unmatched copies are Unclassified. Pipeline.RoleTotals covers successful attributed writes, including repeated payloads. Never infer unique business deliveries from equal sizes.

Pipeline.RunBreakdowns shows all observed factory activities for inspected runs, including other runtimes. CoveredSeconds merges overlapping intervals within the run. UnobservedSeconds may include unavailable activities or orchestration time. An unfinished run has no elapsed split. Treat run IDs and activity names as private.

## Daily service levels

With include-pipelines enabled, pass pipeline-schedule as a JSON array such as
`[{"name":"Export","expectedRuns":1,"deadlineUtc":"07:00","maximumDurationMinutes":30,"minimumFilesWritten":1}]`.
Use these exact keys. The action selects the previous completed UTC day. In PowerShell pass -PipelineSchedule with an array of hashtables and -EndUtc at midnight UTC.

Expected runs are a minimum count of factory runs updated in the window. Missing means fewer updates than expected. Check ADF trigger history before diagnosing a missed start, especially for runs crossing midnight. Deadline and duration apply per run. File minimums require observed Delivery roles on this runtime. Incomplete observations produce Unknown. Results are advisory.

## Monitoring policy

Pass [policy JSON](../examples/policy.json) as the monitoring-policy action input or use -Policy (Get-Content ./examples/policy.json -Raw | ConvertFrom-Json -AsHashtable). Use the exact field names in the example, including the lowercase `thresholds` wrapper. Schedule, objective, fleet and cost options also require the documented spelling. Select only the integer thresholds needed. Enable the relevant VM, pipeline and guest collectors and specify guest-volumes for disk checks. The policy never adds Azure requests. Missing coverage normally yields Unknown and a gap. With a successful worker inventory, the online minimum is breached if even counting every missing status as online would leave too few workers. The exact online count remains unavailable in that case. A failed inventory query still yields Unknown. The report is generated in all three cases. An observed violation of a CPU, memory, disk or queue limit still reports Breach and keeps the gap. For example, a drive with 1 GiB free breaches a 2 GiB minimum even if another selected drive has no observations. Standalone VM checks require a numeric peak and a whole-minute sample count within the stated lookback. If supplied, average and P95 CPU must be consistent with the peak before the rule can pass. Guest checks require numeric minima and boolean coverage flags. Standalone factory policies require numeric success and failure counts, including explicit zeros. Gate mode rejects any policy breach even at Critical severity. Report mode remains advisory. Default health and findings stay independent.

Limits are inclusive. cpuWarningPercent checks peak VM CPU percent. Guest floors apply to observed minimum MiB and the lowest selected drive in GiB. Queue uses the longest attributed copy queue. Failure percent uses failed divided by successful plus failed factory runs. Node count is a snapshot.

When a worker status is missing, the fleet and Action summaries withhold the exact online count. Configuration and audit checks can still prove a minimum from known online workers or a shortfall from the maximum possible count. If the missing status could change the result, the minimum check is Unknown.

## Read-only monitoring audit

Audit is off by default. Set include-audit to true or pass -IncludeAudit. For one factory, also set `factory-group-alerts-only: "true"` or pass `-FactoryGroupAlertsOnly` to restrict metric alert discovery to its supplied resource group. This skips rules stored in other groups and cannot be combined with fleet targets. Without that filter, discovery uses subscription visibility. Get-SHIRAudit reads factory diagnostic settings and visible metric alert rules. With a primary VM it also reads size, extensions and data collection rule associations. Grant only approved read access. Unknown includes denied or unavailable reads and skipped evidence. Review indicates a check did not find the expected signal. Counts describe online nodes, distinct versions, enabled diagnostic settings, provisioned agents and linked rules. Alert matches require a directly scoped rule with a boolean true enabled flag, a matching metric and a nonblank action group reference. Confirm dimensions, group status, destinations and actual notification delivery separately. Audit rows are advisory.

## Factory references

Set include-dependencies to true or pass -IncludeDependencies to list factory pipelines, datasets, linked services and triggers. This requires definition reads. Keep the runner and reports private. The offline edge table traces named triggers, nested activities, child pipelines, datasets and explicit runtime references. It covers the factory, including other runtimes. Dynamic references are unresolved. Implicit defaults, custom activity properties and external consumers can be absent. An empty graph cannot prove a resource is unused.

## Fleet dashboard

Keep the standard primary target. To add runtimes in the same subscription set fleet-targets to a JSON array, for example `[{"group":"rg-demo","factory":"factory-demo","runtime":"ir-secondary","vm":"worker02","vmGroup":"compute-demo"}]`. PowerShell accepts -FleetTargets with an array of hashtables. Up to nine other runtimes are read sequentially with the same context, UTC cutoff, CPU and queue limits, optional VM and pipeline settings and per-target inspection limit. Allow for the additional reads and runner time.

The comparison is advisory. Health, complete, gate and history analysis refer to the primary report. Inspect Fleet rows for individual collection status. Guest queries, audit, definition reads, activity logs, history, policy and mappings are primary-only. Runs and failures are factory-wide and repeat when runtimes share a factory. Never sum those columns. Cross-subscription reports require separate authenticated jobs.

## Measuring daily overhead

Run `pwsh -NoProfile -File ./examples/daily-benchmark.ps1 -Hours 24 -Iterations 5` in a fresh process on each revision. The synthetic fixture maps the primary VM to a node, includes capacity and one copy, checks the gate and writes all four formats locally. It uses no credentials or Azure services. Compare medians after the excluded warm-up. Allocated MiB counts all managed allocations including reclaimed objects. Process peak MiB includes fixture generation and warm-up. Read counts measure calls into the Azure adapter and exclude SDK paging and retries.

A node mapped to the primary VM within one daily request reuses that request’s VM observations, including failed reads. Other VMs and subsequent reports collect independently. The primary and node sections are independent copies.

## Private history storage

Use a dedicated, restricted directory per target outside version control. Save-SHIRHistory writes a schema-checked daily report by UTC cutoff without overwriting. Import-SHIRHistory reads 7 or 30 preceding matching cutoffs. The action accepts history-directory (existing simple workspace folder) and baseline-days. This selects the last completed UTC day and writes one snapshot. The action exports reports before saving history. Reruns retain the first valid snapshot for that target and cutoff. Use a fresh output directory. Daily comparisons require the same recorded node limits, VM and thresholds. Older snapshots without a comparison profile need a fresh baseline. MaxRuns defaults to 100 and allows up to 5000 sequential inspections. Higher values increase API calls and time. CollectionMilliseconds excludes exports. Restore trusted snapshots before the job and retain them privately afterwards. No remote retention or deletion is implicit. Restrict access because full reports contain identifiers.

Outlier compares verified measurements with the median in either direction. The change must reach ChangePercent and exceed three scaled median absolute deviations. A zero MAD still requires a nonzero change. Insufficient history returns null. This advisory does not determine severity.

## Verification and rollout

The compatibility review used Az.Accounts 5.5.5, Az.DataFactory 1.20.2, Az.Monitor 8.1.0 and Az.Compute 11.12.0. Limited live tests covered runtime and VM reads and successful copy activities; failed-copy and incomplete-detail scenarios still require live validation. Run examples/benchmark.ps1 for a synthetic 7,200-observation smoke benchmark. Use `pwsh -NoProfile -File ./examples/factory-benchmark.ps1 -Runs 5000` in a fresh process for synthetic delivery and archive pairs. It measures local processing, export time, output size and peak process working set. Azure round trips are excluded. Azure SDK calls use their provider timeouts and paging. The adapter retries recognized throttling and transient HTTP responses up to three total attempts. Bound total execution with a runner deadline.

Before enabling a schedule, compare a known sandbox runtime against ADF Studio and Azure Monitor for the same UTC window. Confirm the identity can read node status and metrics, check the job summary with an intentionally missing VM, and validate webhook delivery only in an authorised test channel. Leave continuous alerts enabled.

Full JSON and HTML exports are intended for trusted module objects only. Use Export-SHIREvidence for a reduced support bundle. Overlap uses observed copy times. Job counters are snapshots. Use the separate pipeline and incident commands for deeper investigation.

VM IO totals cover observed minute samples for disk reads, writes, inbound and outbound traffic. These are host byte counts, not guest free space or network capacity. The default health gate treats low sample coverage as incomplete.

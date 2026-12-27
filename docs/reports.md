# Interpret report evidence

[SHIRDoctor](../README.md)

## Daily output contract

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

Runtime, node and VM metric requests use the same complete UTC minutes. A request ending at 10:00:30 uses the exclusive cutoff 10:00:00. One-minute runtime averages cover the last 24 hours by default. Memory is in bytes and pickup delay in seconds. Node job counts and VM power are current snapshots. Specify VMResourceGroup for a VM in another group. Missing snapshots or less than 95% sample coverage, including VM CPU and I/O samples when a VM is supplied, flag incomplete data. Zero or negative runtime available-memory readings trigger a warning and mark telemetry as unverified: the reading may indicate pressure or a reporting problem. The default gate fails on missing evidence. Use strict telemetry to reject caution-only data. Known critical findings and warnings take precedence over Unknown.

CPUWarning (85 percent) applies to peak runtime CPU; VMCPUWarning (85 percent) separately applies to peak VM platform CPU when a VM is supplied. QueueWarning (10 tasks) applies to peak queue depth. Set either CPU threshold independently; fleet targets may include VMCPUWarning and the composite action accepts vm-cpu-warning. These are review cues, not sizing recommendations. A constant CPU value can also indicate suspect data, but the default assessment does not establish whether a constant value is genuine.

### Rechecking a saved policy

From 2.35.3, a full daily report collected with a policy records `Requested.Policy` and a copy of the integer limits in `PolicyThresholds`. The gate checks that every requested rule appears exactly once in `PolicyResults` with its original limit, then evaluates the underlying observations. Older reports without these fields can only be checked against the rules they retain. Keep snapshots in trusted storage. These consistency checks cannot authenticate an edited report.

## Daily brief

The dashboard, email and GitHub summary lead with the same three priorities and suggested checks. Critical issues come first. Policy breaches lead the warnings because they can block the gate. Advisories follow warnings. Related symptoms share one item. Expand **More findings** in the compact dashboard for the rest. The optional schema 2 field `Brief` carries these priorities, evidence confidence and comparisons. Older reports still render without it.

**Evidence confidence** describes required measurements. Incomplete means required evidence is missing. Caution flags suspect readings. Complete can still accompany an outage or a policy breach. Check individual coverage rows for optional signals.

With [trusted daily history](operations.md#private-history-storage), compare the immediately preceding 24 hours for the same target, runtime, collection options and comparison profile. Incomplete, ambiguous or incompatible snapshots leave the comparison unavailable. A missing comparison never means zero change. A difference in identifier casing alone preserves history. Older snapshots with repeated factory run IDs cannot supply reliable transfer baselines. SHIRDoctor excludes their pipeline figures while retaining independent host readings.

- **New**, **Recurring** and **Resolved** compare rule IDs observed on one or both days. Resolved means the rule stopped firing. Confirm recovery separately. Eligible rules cover single-node exposure, sustained pressure, version differences, factory failures and guest thresholds when their evidence is available on both days. Trends and incidents need separate review.
- **Changes** highlights absolute differences of at least five percentage points (pp) in peak runtime or VM CPU, or one in peak queue depth, online node count or factory failures. Node counts are snapshots. Factory totals apply across runtimes. These thresholds affect the brief only.

## Evidence rules

Health queries use complete UTC minutes in [start, end). Identical duplicates count once, conflicting duplicates invalidate their minute, and missing values never count as zero. A 24-hour report needs 1,368 distinct valid minutes per required metric. This also applies when Azure returns the same metric in separate blocks. Deployment comparisons use the same distinct minutes. Invalid memory is excluded from statistics and remains a warning. Invalid node-count readings withhold the availability objective even if other readings cover every minute. Legacy summaries without verified minute coverage cannot establish a baseline. VM queries preserve successful signals when a separate read fails. RunsInspected counts successful detail requests, including empty results. RunsFailedToInspect counts inaccessible runs and RunsNotSelected counts runs beyond MaxRuns.

VM CPU summaries include the mean, peak and nearest-rank P95 of observed minute averages. AvailableMemory on the VM is a separate optional Azure metric in bytes. Check Samples before using it. Its absence does not block the default gate. Named I/O series use a batch request with independent retries for missing counters. Assessment.Cautions flags constant runtime CPU over 60 or more minutes and disagreement with a lower VM peak. These are investigation hints, not proof of a permissions issue.

Factory outcome counts and duration statistics use runs updated in the window. A supplied LastUpdated must fall in the requested UTC interval, even when a run started earlier. Older records can omit the update time. A conflicting identity or an invalid update window produces a pipeline gap.

When the provider supplies an activity run ID, SHIRDoctor reconciles it within its pipeline run and retry attempt before counting transfers. An identical replay counts once. Conflicting records and contradictory parent references invalidate the evidence. Distinct attempts and loop iterations remain separate. Activities without IDs retain their original multiplicity. Detailed JSON can include `ActivityRunId` on a copy. Treat this identifier as private.

Factory totals include active and cancelled runs. A run may start or finish before the window if it was updated within it. A supplied start or completion at or beyond the exclusive cutoff contradicts that window and makes the factory evidence unavailable. An identical repeated run ID counts once, before applying the inspection limit. Conflicting observations for one ID make the pipeline evidence unavailable. Unknown statuses cannot establish a success objective. The standalone service-level command expects a completed UTC day for deadlines and withholds verdicts on rolling windows. SuccessPercent is succeeded divided by succeeded plus failed. Cancelled and active runs are listed separately. SuccessfulCopyBytes sums only reported writes attributed to the selected runtime. WeightedBytesPerSecond divides reported bytes by summed positive copy durations for the same successful activities. Overlapping jobs can run concurrently, so this is not link utilisation. Missing measurements remain null. The five longest runs and slowest attributed copies are included.

When updates tie, the inspection limit selects runs by ascending ordinal run ID, ignoring case. A missing retry number and explicit zero identify the same first attempt. Each supplied copy endpoint must fit the known parent bounds, including the endpoints. Both the supplied start and completion must precede the exclusive report cutoff, including on active runs. An activity crossing the cutoff cannot earn delivery credit. The factory outcome remains independently useful. Where the interval is bounded, each queue and copy duration must fit within the elapsed time rounded up to the next whole second. Durations can overlap. A contradictory time produces an inspection error and cannot earn delivery credit. Reports still export for investigation.

The gate, queue policy and transfer history check supplied inspection counts even when the saved report says detail was complete. File targets also check reported totals against attributed copies. The number of copies per run cannot exceed its recorded activity count. Incomplete detail cannot establish a queue pass or a transfer baseline. An observed queue breach and independently verified factory totals remain useful. Where activity breakdowns are supplied, the run, activity name, type, outcome and time interval must support each attributed copy. Older copies with a missing timestamp can use a compatible interval or a genuinely untimed activity. Each interval can support only one copy. Readiness ignores the expected inspection cap but preserves errors from inspected runs.

## Evidence coverage

The coverage table explains which questions the requested signals can answer. Skipped means optional collection was off. Missing includes no observations, including a quiet day without activities. Partial indicates limited coverage. Unreliable includes invalid or flat telemetry. These rows describe visibility and do not assert a root cause or override gate policy.

## Component health

Daily reports separate node status, VM power, core telemetry confidence, guest observations and factory outcomes. Observed guest counters do not imply safe free space. To warn on low minimums use `-IncludeGuestMetrics -GuestMemoryFloorMB 512 -GuestDiskFloorMB 2048 -GuestVolumes C:,D:` with the workspace and VM. Zero disables each threshold. The action equivalents are guest-memory-floor-mb, guest-disk-floor-mb and guest-volumes (C:,D:). Use fail-on Warning to block warnings. Missing selected drive coverage creates a gap for either a disk policy or a warning floor. Use drive labels such as `C:` and `D:`. A non-drive mount cannot satisfy a drive selection. A duplicate or malformed counter invalidates its source. A valid low reading from a separate source can still establish a breach. On replay, sample counts, timestamps and the report window must support any claim of sufficient coverage. Use Test-SHIRGate -StrictTelemetry or strict-telemetry: "true" in Gate mode to reject caution-only data. Flat CPU is excluded from new trend inputs.

## Reading the offline dashboard

**Compact** opens with the most important numbers and actions. **Detailed** expands all sections and includes the single-copy peak even when there was no overlap. Both work offline without scripts or external assets. Collapsed details remain in the file. The [email summary and print styles](operations.md#email-and-print) reuse the same measurements.

- **Attention required** groups related symptoms. Expand diagnostic evidence for the rule IDs and measurements. A warning about counters does not identify a permissions fault.
- **Infrastructure** separates runtime readings from the mapped VM. Charts start at the UTC window boundary and use independent scales. Check sample counts and quality labels. Optional signals can have gaps even when required data is complete.
- **Pipelines and transfers** counts factory runs updated during the window, including active and cancelled runs. Expand the [copy execution timeline](#copy-execution-timeline) to compare intervals. Expand a run for its stages, retry attempts, paired VM minutes and timing across all runtimes. Activity intervals may overlap. P95 is the maximum with fewer than 20 observations.
- **Writes** count bytes reported by successful stages. When at least one [mapped delivery](operations.md#delivery-and-archive) succeeds, the headline counts successful delivery writes only. If only other stages succeed, the headline shows their combined writes. A 1 GB delivery followed by a 1 GB archive yields 2 GB of total writes. Neither figure proves receipt by the destination.

Storage and rates use decimal KB, MB and GB. Memory marked GiB uses powers of 1024. Per-copy details retain exact byte counts. Use the full JSON for calculations.

## Copy execution timeline

In **Pipelines and transfers**, open **Copy execution timeline** to line up timed activities by UTC start. It shows up to the latest 24 timed copies. Idle gaps over five minutes start a new scale. Each bar spans the observed start and end, including for failed attempts. The overlap label compares the displayed intervals and excludes those that only touch. Separate copy and queue figures are reported durations. Their exact placement within a bar is unknown.

VM context uses CPU and memory from paired one-minute observations in the same activity window. Check the matched minute count for partial coverage. The optional `CopyWindows.StartUtc` and `EndUtc` fields distinguish retries with identical activity names. The timeline withholds VM readings for older snapshots without bounds, while individual run details retain the original position and metadata checks. Concurrent activity and host load can coincide without either causing the other.

The chart uses the existing pipeline and VM observations. It makes no new requests. The separate incident timeline still covers operational events.

## Observed availability

Azure timestamps in UTC fields that omit a zone are interpreted as UTC. Explicit offsets and local DateTime values are converted to UTC. The start is inclusive and the end is exclusive.

Availability uses one-minute averages of AvailableNodeNumber. ObservedPercent counts minutes averaging at least one node divided by those minutes plus zero-node minutes. Fractional averages below one are mixed. They remain critical for the gate, with distinct wording from a zero-node observation. Gaps and invalid readings are unobserved. Both interrupt a zero streak and are excluded from the percentage. Period ends are exclusive. These observations cannot establish exact uptime or successful file delivery.

## Per-node workload

Use -IncludeNodeWorkload or include-node-workload for two additional Azure Monitor reads per registered node. Optional -NodeVMMap @{worker='vm01'} or node-vm-map JSON adds VM reads in the same subscription and configured VM group. Use exact registered names. The mapping enables node collection. Missing job counts or no running jobs leave the instantaneous job share undefined. This is not historical load balancing. Node metrics supplement the primary runtime assessment and are excluded from sizing when unverified.

## Diagnostic rules

Daily Findings and Get-SHIRFinding include a stable RuleId, severity, evidence, title and next check. No findings confirm a root cause or change the gate. SHIR001–006 cover flat CPU, invalid memory, a single-node VM discrepancy, redundancy, queued pressure and version drift. VM001–002 flag configured guest limits. ADF001 defaults to 5% failed among successful and failed factory runs. Re-evaluate with -FailurePercent to customise. ADF002 compares weighted write rates. DATA001 reports missing evidence and OPS001 points to critical health observations.

## Failure diagnostics

Pipeline.FailureDiagnostics groups failed activity observations across inspected factory runs, including other runtimes and recovered failures. Occurrences counts activities. The last observed successful pipeline completion can be later than the failure. Hints use error codes and messages locally and export only a category and suggested check alongside identifiers and counts. A failed run without visible failed activities remains in the factory failure counts. Confirm causes in ADF Studio.

## Transfer journeys

For one delivery and one archive per run, map both activity names to Delivery and Archive. Pipeline.Journeys groups attributed stages within each run. BothSucceeded describes observed activity outcomes only. CombinedBytes sums both writes. Repeated roles, loops or retries are ambiguous. ArchiveNotObserved means a completed run with no matching archive in the inspected scope. Check the mapping, window and runtime before treating it as missing. For delivery-only workflows use the delivery stage outcome. No files are opened or matched by size.

## Recovery evidence

Pipeline collection groups explicitly correlated factory reruns only when usable group IDs are exposed. Blank IDs and IDs containing control or formatting characters cannot establish recovery. Recovered requires an earlier observed failure followed by an explicitly latest successful run. Contradictory latest flags, incomplete or reversed intervals and overlapping attempts leave recovery unknown. The span includes waiting between observed runs. Attributed copies use retry numbers only if exposed by the provider. Missing metadata is counted separately. Identical names, output sizes or runs on different schedules never establish retries. Zero observed retries does not establish first-attempt success.

## Concurrent activity

Pipeline reports show peak observed overlapping copy intervals, the first peak and its pipelines, and total wall seconds with at least two observed copies. Queue depth and primary VM CPU are minute averages for the first peak. The sweep clips to the report window and excludes unfinished or untimed intervals. It includes activity queue time. Partial inspection can undercount overlap. The Action withholds overlap outputs and labels the summary unavailable when inspection is incomplete or intervals were skipped. These are activity intervals, not measured SHIR job slots.

## Window reliability

The daily scorecard shows observed good and total counts. Optional action input objectives accepts JSON such as `{"NodeAvailability":99.9,"FactorySuccess":99,"DeliverySuccess":99,"ServiceLevels":95}`. PowerShell accepts -Objectives with a hashtable. Each target is a percentage. Denominators are classified minutes, completed successful or failed factory runs, successful or failed Delivery copies, and assessed schedule rules. Cancellations and pending runs do not count as completed successes or failures. Missing data withholds the applicable verdict. Budget left is allowable failures minus observed failures in that window, in minutes or counts. Burn is observed divided by allowed failures, undefined for 100% targets. Targets are advisory and do not change Gate mode.

## VM pressure during copies

Request pipelines and a primary VM to populate CopyWindows. The activity interval includes queue time. Each overlapping minute uses paired VM CPU and available memory averages. Missing pairs or times leave Signal unknown. The report uses VMCPUWarning and a 1024 MiB memory floor. In daily HTML a saved VM signal that conflicts with the recorded thresholds and measurements appears as Unknown. For custom comparisons pass an empty hashtable to Get-SHIRVMHealth -MinuteCache and reuse it with Get-SHIRCopyWindow -MemoryFloorMB. The cache stays out of exports. Shared VM load, overlapping work and sub-minute transfers limit attribution. Compare the daily throughput trend and inspect endpoints before drawing conclusions.

## Incident timeline

The daily timeline sorts zero-node observations, high VM CPU minutes and observed failed or cancelled factory runs and attributed copies by UTC. An interval ending may mean missing evidence. Enable include-activity-log or -IncludeActivityLog to add Azure Activity Log operation names for the factory and optional primary VM. Requires activity log read access. Each scope is capped at 200 records and hitting the cap marks evidence incomplete. A successful empty read counts as available. A missing or malformed event timestamp leaves a gap. Coverage is partial if another row or scope remains usable and missing if none do. Entries describe observations, not causation. No caller identities or raw event payloads are exported.

## Configuration differences

History enables Drift.Changes against the previous matching UTC cutoff, including when the topology changed. This compares visible node inventory, versions, job limits and primary VM mapping. With include-audit it compares known monitoring counts, direct alert candidates and VM size. Missing observations are skipped. An empty result does not certify unchanged configuration. Mapping changes may come from workflow inputs.

## Historical trends

Pass previously saved daily JSON reports (deserialised objects) via -History and optionally -BaselineDays 30 to Invoke-SHIRDailyReport. Alternatively use `Get-SHIRTrend $today $history -Days 7`. Supply 24-hour reports with matching UTC end times, factory and runtime. Set -EndUtc explicitly to prevent schedule jitter. VM CPU comparisons additionally require the same VM and group. Incomplete pipeline results cannot form a transfer baseline. Changes are relative to the arithmetic mean of prior daily values. No historical data is uploaded or retained automatically.

Compare-SHIRBaseline and Get-SHIRTrend require compatible comparison profiles. Worker name casing alone does not change the profile. Measurement checks use the stated window length and reject incompatible values, such as a mean below the contribution of a single observed peak.

## Capacity

Use -IncludeCapacityAnalysis or the include-capacity action input. The collector reuses the same runtime observations. Five consecutive minutes with queued work and CPU at the warning threshold or memory below 1 GiB trigger a review. Missing minutes break streaks. Flat CPU, invalid values or insufficient aligned coverage prevent sizing conclusions. Slot availability is a snapshot of online nodes only. The planning view recomputes headroom and largest-node loss from worker rows. The gate rejects saved totals or resilience claims that disagree with those rows. If the job snapshot contains a worker missing from the status read, SHIRDoctor preserves the worker statuses and withholds job totals and failover estimates. Review failover when only one node is online. This analysis does not change infrastructure.

CollectionErrors, Guest.QueryErrors and Pipeline.InspectionErrors expose fixed categories when the Azure client provides a status code. AccessDenied describes the attempted Azure query only. It provides no evidence about the Windows service account. CollectionFailed means the cause could not be categorised. Raw exception messages are excluded from these fields.

## Historical dashboard

Enable history to compare the current UTC window with 7 or 30 earlier windows. Each row uses the same target, cutoff and comparison profile. The worker names and limits must agree with that profile. Supplied hourly readings must fit the UTC window and daily range. A complete series must also reproduce the sample count and weighted mean. A contradictory hour is excluded from charts and the affected series cannot establish a comparison. A daily minimum and maximum must each be possible in the supplied hourly buckets or the remaining samples. The claimed pressure streak must fit the sample counts, extrema, hourly means and consecutive hours of proven pressure. Missing minutes can split a streak. Invalid readings are excluded from the affected comparison. A malformed queue peak, for example, leaves the independent VM forecast available. A CPU collection error or disagreement between two copies of one VM reading excludes that reading from day comparisons. Direct history inputs with unsupported schema versions are excluded. Alert drift requires a matching discovery scope on both days, so older snapshots without scope cannot establish that an alert changed. Daily changes are absolute differences versus one and seven days earlier. CPU is VM average percentage, Availability is observed node percentage, Success is completed factory success percentage, GiB counts successful writes including archives, and Rate is weighted MiB/s. Empty cells indicate unavailable evidence. Where a snapshot supplies the underlying observations, SHIRDoctor checks historical write totals, weighted rates, P95 copy times, factory success and observed availability against those observations. A contradiction withholds the affected value. The queue heatmap uses each hour’s UTC start relative to the reporting window. A missing, duplicated or invalid hour leaves a dash in its own column. Recurring findings count distinct windows per rule.

## Transfer anomalies

With history and pipelines enabled the daily report compares successful copy medians per pipeline, activity and role. It needs at least seven matching prior days with complete activity inspection and values for the metric. Bytes, files written, copy seconds, KB/s and queue seconds are flagged for changes of at least 20% exceeding three scaled median absolute deviations. A nonzero change from a constant zero baseline qualifies. Missing activity days are excluded. No flags can also mean insufficient history.

## Next-day load outlook

Enable history and include-capacity. Each signal requires eight consecutive matching daily windows including today. A linear fit predicts one day ahead with a nominal 95% prediction interval (Student t, six residual degrees of freedom), bounded to physical ranges. The model assumes independent, normally distributed errors and a steady trend. Seasonality and workload changes can invalidate it. Review flags a central forecast at or above the configured VM CPU or queue warning. Writes include archives. No extrapolated exhaustion date or sizing advice is inferred from job snapshots.

## Capacity planning

- IncludeCapacityAnalysis produces Plan for today and 7 or 30 matching previous daily windows. Use the same thresholds and topology throughout. RecurringPressure means pressure in two or more windows. Absence of pressure is not evidence that downsizing is safe.
- SlotsAfterLargestLoss subtracts all current jobs, including work on workers outside the online pool, from online limits after removing the largest online limit. This arithmetic does not verify connectivity, job migration or actual failover.
- Optional `-CostScenario @{CurrentHourlyRate=0.4;AlternativeHourlyRate=0.32;Currency='GBP';MonthlyHours=730}` or action cost-scenario JSON models supplied whole-deployment hourly rates only. These are fictional inputs. No price lookup, SKU recommendation, billing access or infrastructure changes occur. Include all relevant charges in both rates before comparing.

# PowerShell reference

[SHIRDoctor](../README.md)

## Daily operations quick start

Use PowerShell 7.4+ on an authorised runner with the [Az modules for your checks](#test-shirprerequisite). Start with a sandbox. Authenticate through an approved federated identity with Azure PowerShell enabled. Keep the production report inside your private workflow.

~~~powershell
Import-Module ./SHIRDoctor/SHIRDoctor.psd1
$ctx = Get-AzContext
if (!$env:SUBSCRIPTION_ID -or $ctx.Subscription.Id -ne $env:SUBSCRIPTION_ID) { throw 'Unexpected subscription' }
$report = Invoke-SHIRDailyReport -ResourceGroupName rg-demo -DataFactoryName adf-demo -IntegrationRuntimeName ir-demo -VMName vm-demo -Context $ctx -IncludePipeline -IncludeCapacityAnalysis
Export-SHIRReport $report ./daily.html Html
Export-SHIRReport $report ./daily.json Json
Export-SHIRReport $report ./daily.md Markdown
Test-SHIRGate $report
~~~

VMName enables VM reads. Specify VMResourceGroup for a separate group. Add -IncludeGuestMetrics with -WorkspaceId for guest counters. EndUtc defaults to the latest complete minute boundary. Assessment.Health describes runtime and VM conditions. Complete and Gaps cover all requested evidence, including pipeline truncation. Test-SHIRGate rejects gaps unless -AllowPartial is explicit. Factory failures are reported separately from runtime severity.

Use `Export-SHIRReport $report ./daily.html Html -View Detailed` to open diagnostic sections by default. The default view is Compact. Both produce [standalone HTML](reports.md#reading-the-offline-dashboard) and may contain resource and pipeline names. Keep reports in an approved private location.

Use `Export-SHIRReport $report ./body.html -Format Email` for a static HTML email body or `Export-SHIRReport $report ./daily.html -Format Html -PrintStyle Branded` for colour printing. Both use the report already in memory. See [email and print](operations.md#email-and-print) for client limits.

Preview both with synthetic data from the repository root.

~~~powershell
./examples/showcase.ps1 -Format Email -Path ./showcase-email.html
./examples/showcase.ps1 -PrintStyle Branded -Path ./showcase.html
~~~

## Optional guest monitoring

Run `Get-SHIRGuestHealth rg-demo vm-demo` to inspect Azure Monitor Agent extension provisioning via Az.Compute. Add `-WorkspaceId $workspaceGuid` with Az.OperationalInsights and workspace query access to read existing Perf and InsightsMetrics series. The two sources are shown separately. QueryFailed may indicate a missing table, unavailable cmdlet or denied query. NoData means the query returned no matching rows. Neither proves a permissions fault. Extension presence alone does not establish data collection. Queries can incur workspace costs. No agents, rules or permissions are changed. Guest counters report minimum MB by volume or memory signal and distinct observed minutes.

## Test-SHIRPrerequisite

Offline analysis and export work without Az. For Azure collection, install Az.Accounts, Az.DataFactory and Az.Monitor from an approved source. Add Az.Compute for VM reads and Az.OperationalInsights for workspace queries. SHIRDoctor never installs these modules.

After sign-in, inspect `Dependencies` for each module's availability, local version and installation guidance. An unavailable command can also indicate an incompatible module version. A permission failure requires a separate access check.

Run `Test-SHIRPrerequisite rg-demo adf-demo ir-demo -SubscriptionId $env:SUBSCRIPTION_ID -VMName vm-demo -IncludePipeline` after login. Add -WorkspaceId for guest reads. This queries an hour of metrics, factory runs updated in that hour and at most one run for activity access. Ready describes evidence collection only. NoRecentRun means activity permissions remain untested. Review Checks and Gaps for partial access. Optional fallback source failures can coexist with sufficient observations. Dependency versions are the highest installed versions discovered locally.

## Local Windows checks

On the authorised SHIR host run `$local = Test-SHIRHost -Hours 24` and inspect `$local.Signals`. This optional command runs separately from the cloud action. Counter samples reflect the caller only. Direct membership in Performance Monitor Users does not determine effective permissions. Localised counter names, access restrictions or missing commands can produce Unavailable. NoData means the probe returned nothing. RuntimeErrors groups up to 100 recent errors by ID without messages. Keep machine and account details private. The command neither switches identities nor modifies services.

## Inventory and schema 1 reports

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

For standalone `Test-SHIRHealth` calls, `-WindowStart` is inclusive and `-WindowEnd` is exclusive. Both accept UTC dates, local dates and ISO timestamps with offsets. A timestamp without a zone uses UTC. If you supply worker names, each must identify a distinct worker. Supply running jobs as nonnegative whole numbers and job limits as positive whole numbers. VM I/O counters require a numeric byte total and a whole sample count. Both default JSON imports and hashtable imports are supported.

## Get-SHIRPipelinePerformance

Query factory runs updated in a UTC window. FactoryRuns and FactoryFailures cover the whole factory, not only the specified runtime. Copy details are filtered by effective runtime; unattributed output is excluded and marks the result incomplete. A runtime label can be a bare name or a name followed by a parenthesised region such as `IR (UK South)`. A missing name, unbalanced parentheses or trailing text leaves attribution incomplete. Activity details are inspected for at most MaxRuns (default 100) most recently updated pipeline runs. WindowStart, WindowEnd, MaxRuns and RunsInspected expose that scope. Results flag truncated or inaccessible detail. A successful activity does not independently verify delivery at the destination.

Pipeline and activity queries can require additional Data Factory query-action permissions beyond Reader. Enable include-pipelines in the composite action to request transfer evidence.

## Get-SHIRBottleneck

Join CPU and memory observations to queue depth by UTC minute. Evidence counts describe concurrent symptoms. Current job saturation is reported separately. Pass memory thresholds in bytes.

## Compare-SHIRBaseline

Supply 7 or 30 previous daily report objects for the same target. Compares daily means to the arithmetic mean of complete prior days. Relative change is undefined for a zero baseline. Use a separate report directory per resource.

## Send-SHIRDigest

Use Export-SHIRReport -Format Html for standalone output. Send-SHIRDigest takes an explicit HTTPS Teams Workflows webhook and trusted host name. Store the URL as a SecureString and use a private persistent state file per target and channel. Run with one writer. A successful send records the UTC cutoff date, target, runtime, health and unique gaps. Repeating a recorded combination on that day is suppressed even after a different state. A changed gap set can trigger a new message. The private 64 KiB receipt file retains one active day and rolls over when a different date is sent. A delivery followed by a local write failure can be retried, so this is best-effort deduplication. No automatic delivery is enabled.

## Invoke-SHIRFleetReport

Pass an array of hashtables with Environment, Context, SubscriptionId, ResourceGroupName, DataFactoryName, IntegrationRuntimeName and optional VMName / VMResourceGroup / VMCPUWarning. Each supplied Az context must match its subscription. ThrottleLimit defaults to 1, up to 8. Results include per-environment peak queue depth and status for comparison. Use ConvertTo-Json -Depth 16 on the combined output.

Parallel checks use a separate PowerShell runspace for each concurrent request. If a worker cannot load the module or collect a report, its target remains in the results with `Unknown` health and a null report. Offline tests exercise distinct synthetic contexts and isolated failures. Verify session behaviour with your installed Az versions before increasing the limit. The daily Action collects its fleet targets sequentially.

## Test-SHIRConfiguration

Audit direct factory-scoped metric alert candidates, enabled diagnostic logs, online node redundancy and version drift against an optional ExpectedVersion. Subscription-wide read visibility affects alert discovery. Review rule dimensions and action routing separately. An enabled rule does not prove delivery.

## Test-SHIRGate

Use the original report or a complete JSON round trip. For schema 2, the gate checks the daily envelope, required observations, requested sources and exact health and policy labels. It recalculates policy results from the report’s measurements. Keep `ComparisonProfile` intact so the gate can recover the configured warning thresholds and selected disk volumes. The gate checks internal consistency and assumes you trust the source of the report and its thresholds.

### Report generation and partial gates

**Current v2 behaviour for operators and reviewers.** `-AllowPartial` is an opt-in switch on `Test-SHIRGate`. It changes the Boolean result for declared gaps. It has no effect on report generation. The GitHub Action exports the requested files first. Report mode remains advisory. Gate mode checks the result afterwards and never enables `-AllowPartial`.

A partial gate can return `$true` while a policy result remains `Unknown`. This is intentional when evidence is genuinely missing, the gap is declared, and all other gate conditions are satisfied. The affected policy still reads `Unknown` and the report still reads `Complete = false`. A known breach or contradictory evidence always blocks approval.

For example, assume a two-worker minimum, a separate queue warning, the default `-FailOn Critical` and no other problems. Each row produces a report.

| Inventory observation | Worker rule | Default gate | With `-AllowPartial` |
| --- | --- | --- | --- |
| Two distinct online workers | Pass | Pass | Pass |
| Inventory query failed | Unknown | Block | Pass |
| Two registered workers, one online and one missing a status | Unknown | Block | Pass |
| One registered worker, status missing | Breach | Block | Block |

The last row is a proven shortfall in 2.35.4. Even if the only registered worker is online, the minimum is two. The exact online count remains unset. In the two unknown cases, the missing observation could change the verdict. A reviewer should flag an approval only when the evidence or other gate settings rule it out.

`-AllowPartial` never overrides `Unknown` or `Critical` **health**, `-FailOn Warning` for a warning, or `-StrictTelemetry` for missing or suspect runtime telemetry. A measured CPU, memory, disk or queue breach remains blocking even if another measurement is missing.

### Consistency checks

Named workers must be distinct, and requested workloads must match their identities. Pipeline bounds, when present, must match the report. If an older pipeline has no bounds, the enclosing report still supplies its exclusive run cutoff. Reversed run or copy intervals prevent approval. The schedule checks supplied factory counts against observed runs before declaring a target met.

Mapped VM counters must fit the same minute window as primary VM counters. A one-hour window can contain at most 60 distinct one-minute samples. Where the collector reused the primary VM read (2.35.0 and later), CPU and I/O readings must agree across both sections. Legacy health assessments remain supported. An aggregate export omits the evidence needed for evaluation.

See examples for opt-in scheduled GitHub Actions and Azure DevOps jobs. Provide an approved runner with Az modules, a federated identity scoped to the scheduled repository branch, and read access. Verify context propagation between steps. The composite action writes a Markdown job summary. FailOn Warning includes critical findings. Missing evidence fails by default. No production schedule is installed.

## Export-SHIREvidence

Create a minimal JSON support bundle from one report and optional UTC deployment timestamps. Compare 30-minute windows either side of each deployment (correlation only). Supply metrics from the same target and period. Configure CPUWarning and MemoryFloor for the built-in rules. Raw names, payloads and logs are excluded. Review operational statistics before sharing.

## Import-SHIRConfiguration

Load schema 1 from examples/health.json. Pass the resulting hashtable to Invoke-SHIRHealthReport with splatting and a separately authenticated Context. Unknown keys are rejected. Use PowerShell 7.4 or newer. During upgrades regenerate pre-0.4 daily snapshots lacking Target. Keep outputs in separate folders per target and restrict report access.

## Module layout and compatibility

Keep both `SHIRDoctor/Public` and `SHIRDoctor/Private` in source and in the package. The loader reads both. Both entry points export only the public commands declared in the manifest. Import the manifest to get normal PowerShell version metadata. Private helpers are readable implementation details and may change between releases. Never store secrets in either folder.

For a 2.x upgrade, run the new commit in Report mode first. Compare the same UTC interval, check `Complete` and the component states, then update your pinned SHA. Allow additional JSON fields in consumers of schema 2. Run `./verify.ps1` to test the action offline and check the packaged exports.

## Verification and packaging

Run `./verify.ps1` from the repository root with Git, Pester 5.7.1 and PSScriptAnalyzer 1.24.0. CI checks the manifest, changelog, static analysis, 95% command coverage and the public exports of both packaged entry points. The Linux job runs in the America/Los_Angeles time zone to catch UTC conversion regressions. Packaging writes `dist/SHIRDoctor`. Tests use local fixtures.

### Manual Gallery publication

1. Verify the reviewed merge commit on `main` and create its matching tag, such as `v2.35.4`. Lightweight and annotated tags both work.
2. Dispatch [Publish SHIRDoctor](../.github/workflows/publish.yml) on `main` with `expected_version` set to `2.35.4` for this version. The workflow requires the dispatch commit, checkout and tag commit to agree and checks the manifest version before building.
3. If `main` has moved beyond the tag, stop and prepare a new reviewed version. Keep published tags immutable. The workflow publishes to PowerShell Gallery only. GitHub releases and Marketplace listings remain separate.

For optional browser checks, run `python tests/report_layout.py` and `python tests/email_layout.py` in a development environment with Python Playwright, its Chromium browser and PowerShell installed. These checks cover offline rendering, keyboard controls, print styles, email contrast fallbacks and page widths from 320 to 1280 pixels. The module and action do not depend on Python.

function Get-SHIRReportStyle {
    param([ValidateSet('Plain', 'Branded')]$PrintStyle = 'Plain')

    $printColors = if ($PrintStyle -eq 'Branded') {
        ':root { -webkit-print-color-adjust:exact; print-color-adjust:exact }'
    }
    else {
        '.banner,.banner p,.brand,.brand span { background:white; color:var(--ink) }'
    }
    @"
* { box-sizing:border-box }
:root { --ink:#142e45; --muted:#4a6377; --accent:#096b67; --line:#d9e4eb; --soft:#f4f8fa }
body { margin:0; background:#eef3f6; color:var(--ink); font:15px/1.5 system-ui,sans-serif; overflow-wrap:anywhere }
main { max-width:1180px; margin:auto; padding:28px 24px }
header, section { border:1px solid var(--line); border-radius:16px; background:white }
.banner { background:linear-gradient(112deg,#122c47 20%,#124a58); color:white; border-radius:15px 15px 0 0; padding:24px 28px }
.brand { display:flex; align-items:center; gap:10px; color:#83efdb; text-transform:uppercase; letter-spacing:2px; font-size:13px; font-weight:750 }
.brand span { color:#d6edef; margin-left:auto; font-size:11px; letter-spacing:1.5px }
.banner p { color:#d2e2eb; margin:3px 0 0 }
h1,h2,h3,p,dl,dd { margin:0 }
h1 { margin-top:10px; font-size:clamp(24px,4vw,34px); line-height:1.25; letter-spacing:-.6px }
h2 { font-size:20px; margin-bottom:12px; letter-spacing:-.4px }
h3 { font-size:16px; line-height:1.4 }
.activity { margin:16px 0 4px }
dl,table,.note { font-variant-numeric:tabular-nums }
dl { display:grid; gap:12px; grid-template-columns:repeat(auto-fit,minmax(min(160px,100%),1fr)) }
dt,.note,.axis,footer { color:var(--muted); font-size:13px; font-weight:450 }
dd { font-weight:650; font-size:16px }
.metrics { padding:20px 10px; gap:0 }
.metrics div { padding:2px 18px; border-left:1px solid var(--line) }
.metrics div:first-child { border:0 }
.metrics dt { font-weight:550 }
.metrics dd:not(.note) { font-size:clamp(21px,2.2vw,26px); letter-spacing:-.6px }
.ok { color:#087150 }
.warn { color:#874400 }
.bad { color:#af2331 }
.info { color:#215c98 }
a { color:var(--accent); font-weight:650; text-underline-offset:4px }
nav { display:flex; flex-wrap:wrap; gap:0 20px; padding:10px 6px; font-size:14px }
nav a { text-decoration:none; padding:7px 0 }
a:hover,summary:hover { text-decoration:underline }
:focus-visible { outline:3px solid #206cca; outline-offset:2px }
section { padding:20px 26px; scroll-margin:12px }
section + section, header + section { margin-top:16px }
section p { margin:5px 0; color:var(--muted) }
.finding { display:grid; grid-template-columns:auto 1fr; gap:12px; align-items:start }
.finding + .finding { margin-top:14px }
.finding p { margin:2px 0 0; font-size:14px }
.badge { padding:3px 9px; border-radius:6px; font-weight:650; font-size:13px }
.badge.warn { background:#fff0d4 }
.badge.bad { background:#ffe7e7 }
.badge.info { background:#e7f2ff }
.charts { display:grid; grid-template-columns:repeat(3,1fr); gap:14px; margin:18px 0 10px }
article { min-width:0; border-radius:10px; background:var(--soft); padding:14px 16px }
article p { margin:3px 0 8px; font-size:13px }
article svg { display:block; width:100%; height:82px }
.axis { display:flex; justify-content:space-between; margin-top:4px; font-size:12px }
.copy-group { margin-top:14px; font-variant-numeric:tabular-nums }
.copy-scale { display:flex; flex-wrap:wrap; justify-content:space-between; gap:2px 12px; font-size:13px; background:var(--soft); padding:8px 12px; border-radius:8px }
.copy-lanes { list-style:none; padding:0; margin:0 }
.copy-lanes li { display:grid; grid-template-columns:minmax(0,24%) minmax(0,1fr); gap:16px; align-items:center; margin:0; padding:10px 12px; font-size:14px; border-bottom:1px solid var(--line) }
.copy-track { position:relative; margin:6px 0; height:10px; border-radius:3px; background:var(--soft); overflow:hidden }
.copy-bar { position:absolute; border-top:10px solid var(--muted); border-radius:3px; min-width:2px }
.copy-bar.Delivery { border-color:var(--accent) }
.copy-bar.Archive { border-color:#3864a0 }
.copy-bar.Staging { border-color:#7751a2 }
.copy-bar.Backup { border-color:#965515 }
details { margin-top:12px; border-top:1px solid var(--line) }
summary { cursor:pointer; padding:10px 0 3px; color:var(--accent); font-size:14px; font-weight:650 }
summary::marker { font-size:12px }
details[open] > summary { padding-bottom:9px }
details + details { margin-top:7px }
details[open] { margin-bottom:10px }
details .facts { background:var(--soft); padding:12px; border-radius:8px }
code { font-size:13px }
li + li { margin-top:6px }
.table { margin:14px 0 8px }
.scroll { overflow-x:auto; margin-top:8px }
table { border-collapse:collapse; width:100%; text-align:right; font-size:14px }
th,td { padding:9px 12px; border-bottom:1px solid var(--line); max-width:28ch; overflow-wrap:break-word }
th { background:var(--soft); font-size:13px; color:#364f63; font-weight:600; vertical-align:bottom }
td { vertical-align:top }
th:first-child,td:first-child { text-align:left }
.heatmap th,.heatmap td { white-space:nowrap; padding:6px }
footer { padding:20px 4px }
footer a { float:right; margin-left:20px }
@media screen and (max-width:900px) {
    main { padding:14px }
    .metrics { grid-template-columns:repeat(2,minmax(0,1fr)); gap:12px 0; padding:16px 4px }
    .metrics div:nth-child(odd) { border:0 }
    .metrics div:last-child:nth-child(odd) { grid-column:1/-1 }
    .charts { gap:8px }
    article { padding:12px }
}
@media screen and (max-width:640px) {
    body { font-size:14px }
    main { padding:8px }
    .banner,section { padding:16px }
    .brand { gap:6px; font-size:11px; letter-spacing:1px }
    .brand span { font-size:10px; letter-spacing:.5px }
    .metrics div { padding:0 10px }
    nav { gap:0 14px }
    .charts,.finding { grid-template-columns:1fr }
    .copy-lanes li { grid-template-columns:1fr; gap:4px; padding:10px 0 }
    .finding { gap:6px; justify-items:start }
    .facts { grid-template-columns:repeat(2,minmax(0,1fr)) }
    dd { font-size:15px }
    th,td { padding:7px 8px }
    summary { padding:13px 0 8px }
}
@page { margin:12mm }
@media print {
    $printColors
    body { background:white; font-size:9pt; line-height:1.35 }
    main { padding:0 }
    nav,footer a { display:none }
    .banner { padding:10pt 13pt }
    h1 { margin-top:4pt; font-size:17pt }
    h2 { font-size:12pt; margin-bottom:6pt }
    h3,dd { font-size:9pt }
    dt,.note,.badge,.finding p,.axis,code,article p,footer { font-size:8pt }
    .metrics,.facts { grid-template-columns:repeat(auto-fit,minmax(88pt,1fr)) }
    .metrics { padding:8pt 3pt }
    .metrics div { padding:0 6pt; display:grid; grid-row:span 3; grid-template-rows:subgrid }
    .metrics dd:not(.note) { font-size:12pt }
    section { padding:8pt 0 0; border:0 }
    section + section, header + section { margin-top:0 }
    .finding + .finding,.activity { margin-top:6pt }
    .facts { gap:5pt }
    details .facts,article { padding:6pt }
    .charts { gap:6pt; margin:8pt 0 3pt }
    article svg { height:40pt }
    details,details + details { margin-top:4pt }
    details[open] { margin-bottom:0 }
    summary,details[open] > summary { display:block; padding:3pt 0 1pt; font-size:9pt }
    .table { margin:6pt 0 3pt }
    .copy-group { margin-top:6pt }
    .copy-scale,.copy-lanes li { font-size:8pt; padding:4pt; gap:4pt }
    .copy-track { height:4pt; margin:2pt 0 }
    .copy-bar { border-top-width:4pt }
    .scroll { overflow:visible; margin-top:3pt }
    th,td { font-size:8pt; padding:3px; overflow-wrap:anywhere }
    .heatmap th,.heatmap td { white-space:normal; padding:1px; font-size:6pt }
    /* Keep run summaries. Omit closed controls and otherwise empty sections. */
    section:not(#transfers) details:not([open]),
    section:not(#transfers):not(:has(> :not(h2,details), > details[open])) { display:none }
    footer { padding:8pt 0 0 }
    header,tr,.finding,.charts,.facts,li,footer { break-inside:avoid }
    h2,h3,summary,thead,.charts,#transfers details > p { break-after:avoid }
}
"@
}

# Accessibility

SHIRDoctor aims to make an operational report usable with a keyboard, at increased zoom and without relying on colour. The standalone HTML report works offline. It uses headings, tables, expandable details and text for health states. The hourly chart values also appear in a table. Queue cells contain numbers or a dash for unavailable data.

## Reading the report

Use Tab to reach section links, disclosure controls and scrolling tables. The Detailed view opens all sections for reading or printing. Press Enter or Space on a summary to show details. On a narrow screen, scroll the table horizontally. JSON provides the structured data for alternative presentations. Markdown provides a shorter summary.

The static email uses text labels, table headers and visible counts without interactive controls. Its summary is shorter than the dashboard. Choose Detailed before printing if you want all the diagnostic sections expanded.

## Support and known limitations

The report targets modern browsers. Automated layout and keyboard checks cover Chromium. Very wide tables can require horizontal scrolling and print layouts may lose columns. Screen reader and browser combinations have not been comprehensively tested. No formal accessibility conformance is claimed.

[Report an accessibility barrier](https://github.com/AShakerQA/shir-doctor/issues/new?template=accessibility.yml). Describe the task, browser, zoom or assistive technology if relevant, what happened and what would help. Use fictional examples and omit operational data.

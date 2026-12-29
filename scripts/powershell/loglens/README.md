# LogLens

A single-file Windows PowerShell 5.1 tool (packaged in the same hybrid `.bat` layout as `hybrid-scripts`) that turns log files and CSV/TSV exports into a quick terminal summary showing errors, recurring patterns, spikes, top affected users/targets, and data anomalies.

No ExecutionPolicy changes, external modules, or admin rights are needed.

## Files

```text
loglens/
|-- LogLens.bat
|-- README.md
|-- samples/
|   |-- access.log
|   |-- app.log
|   |-- events.jsonl
|   `-- orders.csv
`-- tests/
    `-- Test-LogLens.ps1
```

## Supported Formats (Auto-Detected)

- **Application / server logs (`AppLog`)**: plain text with ISO, syslog, or bracketed timestamps, `FATAL`/`ERROR`/`WARN`/`INFO`/`DEBUG` levels, component names, and automatic multiline stack trace grouping.
- **Structured logs (`Json`)**: JSON Lines (`.jsonl` / `.ndjson`) and JSON arrays (`.json`), plus malformed JSON line detection.
- **CSV & TSV files (`Csv` / `Tsv`)**: column profiling (type, missing %, unique count, min/avg/max), malformed rows, exact duplicates, duplicate IDs, negative values, statistical outliers, and rows matching error/failure keywords.
- **HTTP access logs (`AccessLog`)**: Nginx/Apache Common and Combined Log Format with `2xx`/`3xx`/`4xx`/`5xx` counts, top failing endpoints, and top client IPs with error rates.

## Requirements

- Windows 10 or Windows 11
- Windows PowerShell 5.1

## Usage

- Drag and drop any `.log`, `.jsonl`, `.csv`, or `.tsv` file onto `LogLens.bat`.
- Or double-click `LogLens.bat` and paste a file path when prompted.
- Or run it from Command Prompt / PowerShell:

```bat
LogLens.bat samples\app.log
LogLens.bat samples\events.jsonl
LogLens.bat samples\orders.csv -OutHtml report.html
LogLens.bat samples\orders.csv -Detailed
LogLens.bat samples\access.log -OutJson report.json
LogLens.bat samples\app.log -MinLevel Error -Search timeout
LogLens.bat samples\app.log -CheckOnly -Silent
```

## Options

| Parameter | Default | What it does |
|---|---|---|
| `-Path` | *(positional)* | One or more file paths or wildcards |
| `-Format` | `Auto` | Override auto-detection: `Auto`, `AppLog`, `Json`, `Csv`, `Tsv`, `AccessLog` |
| `-Top` | `8` | Max items to show in top error patterns, endpoints, IPs, and samples |
| `-MinLevel` | `All` | Filter log severity: `All`, `Warn`, `Error` |
| `-Search` | *(none)* | Regex or substring filter |
| `-Detailed` | `$false` | Show the full column profile table and extra raw samples |
| `-NoColor` | `$false` | Plain text output without console colors |
| `-OutJson` | *(none)* | Save the full structured report to a JSON file |
| `-OutHtml` | *(none)* | Save a self-contained HTML report to a file |
| `-CheckOnly` | `$false` | Exit `0` if health is `OK`, or `1` if `WARN`/`CRITICAL` |
| `-Silent` | `$false` | Hide screen output and skip `pause` (writes to the log file only) |

## Notes

- Keep the `:: === POWERSHELL ===` marker line in `LogLens.bat` as it is, since the batch header splits the file on that exact line.
- Logs go to `C:\TempLogs\LogLens.log` (falling back to `%TEMP%\LogLens.log` if `C:\TempLogs` is not writable) and rotate to `.old` at 5 MB.
- Exit codes: `0` = OK, `1` = error or issues found with `-CheckOnly`, `2` = PowerShell not found, `4` = another copy is already running, `99` = unexpected error.
- Run `.\tests\Test-LogLens.ps1` in PowerShell to verify PS 5.1 compatibility and run the sample checks.

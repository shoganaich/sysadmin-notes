# Hybrid Scripts

Single-file Windows `.bat` scripts that keep a small batch header at the top and a PowerShell 5.1 script at the bottom, separated by a `:: === POWERSHELL ===` line.

When I need to drop a repair or setup script onto a workstation or run it from a scheduled task, keeping a `.bat` and a `.ps1` together gets annoying. With this layout there is only one file to copy: double-click it (as Administrator), the batch part checks admin rights and starts PowerShell, and PowerShell reads everything below the marker and runs it without creating temp files or using Base64.

## Files

```text
hybrid-scripts/
|-- template-bundled-script.bat
|-- fix-windowsaudio.bat
|-- repair-ics-auto.bat
|-- repair-quectel-gps.bat
`-- ethernet-ip-config.bat
```

- **[template-bundled-script.bat](template-bundled-script.bat)** - starter template for new scripts. Includes the admin check, `-CheckOnly` and `-Silent` flags, log rotation, a single-run lock (`Mutex`), and a `Wait-Until` helper.
- **[fix-windowsaudio.bat](fix-windowsaudio.bat)** - checks and repairs common Windows 10/11 audio failures: stopped audio services, a hung `audiodg.exe`, frozen Intel SST / AMD / HD Audio DSP buses, and errored audio devices. Pass `-IncludeMediaReset` to also bounce USB docks and headsets.
- **[repair-ics-auto.bat](repair-ics-auto.bat)** - repairs Windows Internet Connection Sharing (ICS) from a public adapter (default `Wi-Fi`) to a private adapter (`192.168.137.1/24`). Runs in 32-bit PowerShell so `HNetCfg.HNetShare` works reliably, backs up and clears stale WMI `HomeNet` entries, turns on reboot persistence, checks for IP conflicts, and can stop and restart an optional watchdog service.
- **[repair-quectel-gps.bat](repair-quectel-gps.bat)** - resets and checks Quectel GPS/GNSS hardware (`MI_00` modem, `MI_03` NMEA COM port, and Location Sensor), restarts the Windows Location service (`lfsvc`) and an optional collector service, and can read the COM port directly with `-TestComPort` to confirm NMEA output.
- **[ethernet-ip-config.bat](ethernet-ip-config.bat)** - interactive tool to switch an Ethernet adapter between a static IPv4 address and DHCP. Checks whether the chosen IP is already in use, logs the change, tests the gateway and DNS, and rolls back to the previous settings if applying fails.

## Requirements

- Windows 10 or Windows 11
- Windows PowerShell 5.1
- Administrator rights

## Usage

Right-click a script and choose **Run as administrator**, or run it from an elevated Command Prompt:

```bat
fix-windowsaudio.bat -CheckOnly
fix-windowsaudio.bat -IncludeMediaReset
repair-ics-auto.bat -CheckOnly
repair-quectel-gps.bat -TestComPort
```

Add `-Silent` when running from a scheduled task or RMM tool so the script skips `pause` and writes only to its log file in `C:\TempLogs\`.

For `repair-ics-auto.bat` and `ethernet-ip-config.bat`, open the file and edit the `$Config` block at the top of the PowerShell section first to match your adapter names, subnet, and DNS servers.

## Exit Codes

| Code | Meaning |
|---|---|
| `0` | Success (or all checks passed with `-CheckOnly`) |
| `1` | Failed, partial failure, or `-CheckOnly` found a problem |
| `2` | Required hardware or PowerShell not found |
| `3` | Target Quectel interfaces not found (`repair-quectel-gps.bat`) |
| `4` | Another copy of the script is already running |
| `99` | Unexpected script error |

## Notes

- Keep the `:: === POWERSHELL ===` marker line as it is, since the batch header splits the file on that exact line.
- Save these files as UTF-8 with Windows (CRLF) line endings.
- Logs go to `C:\TempLogs\` and rotate to `.old` once they reach 5 MB.
- `repair-ics-auto.bat` saves WMI `HomeNet` backups as `C:\TempLogs\HNet_Backup_*.xml` and keeps the newest 5.
- Test any network or device-reset script on a non-production machine first.

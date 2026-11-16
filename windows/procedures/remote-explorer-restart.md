# Remote Explorer Restart and Event Investigation

## Purpose

Use this note when a user's desktop session appears hung, the taskbar or Start menu is unresponsive, or a remote Windows workstation needs a quick investigation before a reboot or escalation.

These commands are intended for support scenarios where you have permission to access a remote computer and need to validate basic connectivity, restart Explorer, and review relevant event logs.

> **Important:** Run these commands only on systems you are authorized to manage. Restarting Explorer affects the user's desktop session and may interrupt open work.

---

## 1. Confirm remote connectivity and access

Test basic connectivity:

```powershell
Test-Connection PC01 -Count 1
```

Check that WMI responds:

```powershell
Get-WmiObject Win32_OperatingSystem -ComputerName PC01
```

Check the signed-in user:

```powershell
Get-CimInstance Win32_ComputerSystem -ComputerName PC01 | Select-Object UserName
```

---

## 2. Restart Explorer remotely

### Option A: PowerShell remoting (requires WinRM)

```powershell
Invoke-Command -ComputerName PC01 -ScriptBlock {
    Stop-Process -Name explorer -Force
    Start-Process explorer.exe
}
```

### Option B: WMI process termination and restart

```powershell
(Get-WmiObject Win32_Process -ComputerName PC01 -Filter "Name='explorer.exe'").Terminate()
Invoke-WmiMethod -ComputerName PC01 -Class Win32_Process -Name Create -ArgumentList 'explorer.exe'
```

### Option C: Remote taskkill plus start-process

```powershell
taskkill /S PC01 /IM explorer.exe /F
Invoke-Command -ComputerName PC01 -ScriptBlock { Start-Process explorer.exe }
```

### Option D: Create Explorer remotely via WMI

```powershell
Invoke-WmiMethod -ComputerName PC01 -Class Win32_Process -Name Create -ArgumentList 'explorer.exe'
```

### Option E: Terminate Explorer remotely via WMI

```powershell
(Get-WmiObject Win32_Process -ComputerName PC01 -Filter "Name='explorer.exe'").Terminate()
```

### Verify Explorer is running

```powershell
Get-WmiObject Win32_Process -ComputerName PC01 -Filter "Name='explorer.exe'" |
    Select-Object ProcessId, SessionId
```

### Launch Explorer interactively with PsExec

```cmd
psexec \\PC01 -i explorer.exe
```

When the remote creation succeeds, WMI returns a successful exit value similar to:

```text
ProcessId   : 1296
ReturnValue : 0
```

`ReturnValue : 0` means the remote creation of `explorer.exe` succeeded.

---

## 3. Quick event investigation

### System critical and error events during the incident window

```powershell
Get-WinEvent -ComputerName PC01 -FilterHashtable @{
    LogName = 'System'
    Level = 1,2
    StartTime = (Get-Date).Date.AddHours(8)
    EndTime = (Get-Date).Date.AddHours(8).AddMinutes(15)
} | Select-Object TimeCreated, Id, LevelDisplayName, ProviderName, Message
```

### Application critical and error events during the incident window

```powershell
Get-WinEvent -ComputerName PC01 -FilterHashtable @{
    LogName = 'Application'
    Level = 1,2
    StartTime = (Get-Date).Date.AddHours(8)
    EndTime = (Get-Date).Date.AddHours(8).AddMinutes(15)
}
```

### Search for Explorer-related events

```powershell
Get-WinEvent -ComputerName PC01 -FilterHashtable @{
    LogName = 'Application'
    StartTime = (Get-Date).Date.AddHours(8)
    EndTime = (Get-Date).Date.AddHours(8).AddMinutes(15)
} | Where-Object { $_.Message -match 'explorer\.exe' }
```

### Unexpected shutdowns (Event ID 6008)

```powershell
Get-WinEvent -ComputerName PC01 -FilterHashtable @{ LogName = 'System'; Id = 6008 } -MaxEvents 10
```

### Review events before reboot

```powershell
Get-WinEvent -ComputerName PC01 -FilterHashtable @{
    LogName = 'System'
    StartTime = (Get-Date).Date.AddHours(7).AddMinutes(50)
    EndTime = (Get-Date).Date.AddHours(8).AddMinutes(12)
} | Sort-Object TimeCreated | Select-Object TimeCreated, Id, ProviderName, LevelDisplayName
```

### Check for BSOD / BugCheck events

```powershell
Get-WinEvent -ComputerName PC01 -FilterHashtable @{ LogName = 'System'; Id = 1001 } -MaxEvents 20
```

### Check Windows Error Reporting system crashes

```powershell
Get-WinEvent -ComputerName PC01 -FilterHashtable @{
    LogName = 'System'
    ProviderName = 'Microsoft-Windows-WER-SystemErrorReporting'
} -MaxEvents 20
```

### Inspect plug-and-play driver warnings (Event ID 219)

```powershell
Get-WinEvent -ComputerName PC01 -FilterHashtable @{ LogName = 'System'; Id = 219 } |
    Select-Object TimeCreated, Message
```

### Get full details for Event ID 219 during the incident window

```powershell
Get-WinEvent -ComputerName PC01 -FilterHashtable @{
    LogName = 'System'
    Id = 219
    StartTime = (Get-Date).Date.AddHours(8)
    EndTime = (Get-Date).Date.AddHours(8).AddMinutes(15)
} | Format-List *
```

### Check the Explorer process start time

```powershell
Get-CimInstance Win32_Process -ComputerName PC01 -Filter "Name='explorer.exe'" |
    Select-Object Name, CreationDate
```

---

## 4. Useful event IDs

| Event ID | Meaning |
|----------|---------|
| 41 | Kernel-Power (unexpected shutdown or reboot) |
| 6008 | Previous shutdown was unexpected |
| 1000 | Application crash |
| 1001 | BugCheck / Windows Error Reporting |
| 1002 | Application hang |
| 219 | Driver failed to load |
| 7000 | Service startup failure |

---

## 5. Typical support workflow

1. Confirm the computer is reachable with `Test-Connection` and `Get-WmiObject`.
2. Check the signed-in user and whether `explorer.exe` is present.
3. Restart Explorer with a safe remote method.
4. Review the relevant System and Application logs for the same incident window.
5. Correlate the event timeline with user impact before escalating or rebooting the device.

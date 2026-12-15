# Laptop Fan Control with NBFC

How I got both fans on my laptop under control on Linux with [nbfc-linux](https://github.com/nbfc-linux/nbfc-linux) (NoteBook FanControl).

My laptop is an **Acer Nitro AN515-54** (i5-9300H, GTX 1650) running CachyOS. It has two fans, one for the CPU and one for the GPU. On Windows, the NitroSense app can push each of them to about 6000 RPM.

Use this note if:

- the `nbfc_service` won't start
- there's no config for your laptop, or the one you use only controls one fan
- you want to find out which registers control your fans

> **Careful:** fans are controlled by writing numbers into the laptop's embedded controller (EC). Write to the wrong place and a fan can stop, or get stuck at full speed until you reboot. Read before you write, and make sure there's always a way to give the fan back to the laptop's own control.

---

## 1. Is the service running?

```bash
systemctl status nbfc_service --no-pager
journalctl -u nbfc_service -b --no-pager | tail -20
nbfc status -a
```

Mine had been failing on every boot with this:

```text
ResetAcpiMethod: /proc/acpi/call: No such file or directory
```

The config I used needs the `acpi_call` module, and it wasn't loaded. My `acpi_call` package only worked with the plain Arch kernel, not the CachyOS kernel I actually boot:

```bash
lsmod | grep acpi_call                    # nothing
pacman -Ql acpi_call | grep '\.ko'        # only for the plain kernel
```

I swapped it for `acpi_call-dkms`, which works with every kernel (how: [Arch / CachyOS Update Troubleshooting](arch-update-troubleshooting.md#4-removing-a-kernel-another-package-needs)). Then:

```bash
sudo modprobe acpi_call && sudo systemctl reset-failed nbfc_service && sudo systemctl restart nbfc_service
```

From then on the module loads by itself at boot.

---

## 2. Look for a config for your laptop

```bash
nbfc get-model-name        # shows your model, e.g. Acer Nitro AN515-54
nbfc config -r             # suggests configs that might fit
ls /usr/share/nbfc/configs | grep -i nitro
```

**Also look on GitHub before you do anything else.** The configs that come with nbfc-linux are only as new as your version of it. My version (0.4.1) had no config for the AN515-54, but the project's GitHub did, and version 1.0.0 included it. I only found out after doing all of section 3 by hand.

- Search: <https://nbfc-linux.github.io/>
- The file itself: `https://raw.githubusercontent.com/nbfc-linux/nbfc-linux/main/share/nbfc/configs/<Model>.json`

Until then I'd been using the **Acer Aspire E1-570G** config. It worked, but only for the CPU fan.

---

## 3. Find the fan registers yourself

Only needed if there's no config for your laptop. My results matched the official config exactly, so this does work.

The laptop's firmware has tables (DSDT and SSDTs) that describe how the hardware is controlled. Copy them and turn them into readable text with `iasl` (it comes with `acpica`, which nbfc already needs):

```bash
mkdir -p ~/acpi && cd ~/acpi
sudo cat /sys/firmware/acpi/tables/DSDT > dsdt.dat
sudo sh -c 'for t in /sys/firmware/acpi/tables/SSDT*; do cat "$t" > "$(basename "$t" | tr A-Z a-z).dat"; done'
sudo chown "$USER": *.dat
iasl -d dsdt.dat
for f in ssdt*.dat; do iasl -e dsdt.dat -d "$f"; done
```

What I found:

- **The E1-570G config's `FANG` and `FANW` don't know anything about fans.** They just read or write one value at whatever address you give them. The firmware doesn't say which address is which fan.
- **The real fan controls are in Acer's gaming code**, the same thing NitroSense uses on Windows. Check that your laptop has it, and find it in the tables:

  ```bash
  ls /sys/bus/wmi/devices/ | grep 7A4DDFE7
  grep -n 'Method (WMBH' ssdt*.dsl
  ```

  On mine it was in an SSDT. Its function `0x10` sets a fan's speed (0-100 %): fan 1 is the CPU fan, stored as `CPUF`, and fan 4 is the GPU fan, stored as `GPUF`.
- **Then work out where `CPUF` and `GPUF` sit.** The `Field (ECMM, …)` block lists every value in order, so you can count down to them:

| Register | Name | What it is |
|---|---|---|
| 19-20 | `C1FR` | CPU fan speed in RPM |
| 21-22 | `G1FR` | GPU fan speed in RPM |
| 55 | `CPUF` | CPU fan setting, 0-100 % |
| 58 | `GPUF` | GPU fan setting, 0-100 % |

There's also a switch between "laptop controls the fan" and "you control the fan": register 33 for the GPU fan, 34 for the CPU fan. Those aren't named in my firmware. I took them from the config for the AN515-51, a similar model, and the test below showed they work.

---

## 4. Test it by hand

Reading is safe, so start there:

```bash
sudo ec_probe read -w 19   # CPU fan RPM
sudo ec_probe read -w 21   # GPU fan RPM
sudo ec_probe read 33      # GPU fan mode, 16 means the laptop is in control
sudo ec_probe read 58      # GPU fan setting
```

Then a short test that sets the GPU fan to 100 %, then 20 %, and always hands it back to the laptop at the end, even if you press Ctrl-C:

```sh
#!/bin/sh
restore() { ec_probe write 58 50; ec_probe write 33 16; }
trap restore EXIT INT TERM
ec_probe write 33 48            # take over the GPU fan
ec_probe write 58 100; sleep 6; ec_probe read -w 21
ec_probe write 58 20;  sleep 8; ec_probe read -w 21
```

The fan went from 3260 RPM to **6122 RPM** at 100 %, the same as NitroSense on Windows. It slows down slowly, so after 8 seconds at 20 % it had barely dropped.

---

## 5. Use the official config and fix the GPU fan's sensor

```bash
sudo nbfc config --set "Acer Nitro AN515-54"
sudo systemctl restart nbfc_service
nbfc status -a
```

Two things that tripped me up:

- **nbfc-linux 1.0.0 removed `nbfc config -a`.** Use `nbfc config --set` instead.
- **Restart with `systemctl`, not `nbfc restart`.** `nbfc restart` starts the service outside systemd. It still runs, but systemd thinks it's stopped and won't restart it if it crashes.

If you made your own config, it lives in `/var/lib/nbfc/configs/` and wins over the official one with the same name. Delete yours once the official one arrives, or you'll miss its fixes.

**The GPU fan was following the CPU temperature.** If a config doesn't say which temperature each fan should follow, both follow the CPU. You can check and fix that:

```bash
nbfc sensors show
# #1 (GPU fan):  Sensors: @CPU (default)

sudo nbfc sensors set -f 1 -s @GPU
sudo systemctl restart nbfc_service
# #1 (GPU fan):  Sensors: @GPU (service config)
```

The setting is saved in `/etc/nbfc/nbfc.json`, so updates don't undo it. I also sent the fix to the project so other AN515-54 owners get it: [nbfc-linux/nbfc-linux#322](https://github.com/nbfc-linux/nbfc-linux/pull/322).

---

## 6. Check that it works under load

Leave this running in one terminal:

```bash
watch -n2 nbfc status -a
```

And in another, put load on every CPU core for 60 seconds (fish shell syntax):

```fish
for i in (seq (nproc)); timeout 60 sh -c 'while :; do :; done' &; end
```

What I saw:

- **CPU:** went from 71 °C to 87 °C in about 10 seconds, and the fan went to 100 %. It never slowed itself down to cool off; the limit for this CPU is 100 °C.
- **GPU:** `prime-run vkcube --present_mode 0` (a spinning cube with no frame limit) kept the GPU 96 % busy, but only at about 23 W, half of what it can draw. It settled at 56 °C. A game or a real GPU benchmark would push it harder.

## Things I learned about nbfc configs

- `UpThreshold` is when the fan moves **up from** that step, not when that step starts. If the first step has `UpThreshold: 0`, the fan jumps straight to the second step.
- Older configs use `LegacyTemperatureThresholdsBehaviour: true`, which reads the thresholds differently. Don't mix the two.
- `ReadWriteWords: true` reads two registers at once, which gives real RPM numbers. But it also writes two at once, so writing register 58 also changes 59.
- You can check a config without touching the hardware. Build `src/test/test_model_config.c` from the nbfc-linux repo and run it on the file. It shows the fan speed at every temperature.

## See also

- [Arch / CachyOS Update Troubleshooting](arch-update-troubleshooting.md)
- [nbfc-linux](https://github.com/nbfc-linux/nbfc-linux), and its manuals: `man nbfc`, `man nbfc_service.json`, `man ec_probe`
- [Arch Wiki: Fan speed control](https://wiki.archlinux.org/title/Fan_speed_control)

# Arch / CachyOS Update Troubleshooting

What I learned from one CachyOS update that didn't go smoothly. It applies to Arch too.

Four things went wrong:

1. The update was blocked by a package the repos didn't have yet.
2. Pacman said my firmware was "newer" than the repo's, when it was actually 8 months old.
3. Every update printed errors about missing NVIDIA modules.
4. I couldn't remove a kernel because another package needed it.

> **Before anything else:** if pacman asks whether to skip a kernel, headers or driver package, say **no**. Read section 1 first.

---

## Cheat sheet

| What you see | What it means | What to do |
|---|---|---|
| `cannot resolve "pkg>=x", a dependency of "y"` | `y` needs a newer `pkg` than the repos have right now | Say N and try again later |
| `local (1:2026…) is newer than core (2026…)` | Your package has a `1:` in front that the repo's doesn't | Reinstall it by name, once |
| `local (0.15.0-3) is newer than extra (0.15.0-2)` | CachyOS's build is a little ahead of Arch's | Ignore it |
| `ERROR: module not found: 'nvidia'` | One of your kernels has no NVIDIA driver | Remove that kernel, or add the driver for it |
| `removing linux breaks dependency 'linux' required by X` | Package X only works with that kernel | Swap X for its `-dkms` version first |

---

## 1. The update is blocked

What I got:

```text
warning: cannot resolve "pahole>=1:1.32-2", a dependency of "linux-cachyos-headers"
:: The following package cannot be upgraded due to unresolvable dependencies:
      linux-cachyos-headers

:: Do you want to skip the above package for this upgrade? [y/N]
```

CachyOS had released new kernel headers that need a newer `pahole`, but that `pahole` hadn't reached the normal repos yet. Nothing was wrong with my machine. It was a timing problem.

**Say N.** That cancels the whole update and nothing gets installed.

If you say y, you get the new kernel without its matching headers. Anything built with DKMS (VirtualBox, `acpi_call-dkms`, …) needs those headers, so it stops working the next time you boot. You can see what uses DKMS with:

```bash
dkms status
```

I also thought about holding back the whole kernel instead. That doesn't work either: the same update moved the NVIDIA driver from 615 to 620, and the new driver only works with the new kernel. You'd end up holding back half the system.

So just wait a day or two. To check if the fix has arrived:

```bash
sudo pacman -Sy && pacman -Si pahole | grep Version
```

You need the `-Sy`, or you're looking at the package list from your last update. Running `-Sy` just to check is fine, but don't install single packages with `pacman -S` until the full update is done.

---

## 2. "local is newer" warnings

```text
warning: pacutils: local (0.15.0-3) is newer than extra (0.15.0-2)
warning: linux-firmware: local (1:20260309-1) is newer than core (20261124-1)
```

The first one is nothing. CachyOS rebuilds some Arch packages and their number ends up a bit higher.

The second one is a real problem. The `1:` at the start is called an **epoch**, and pacman checks it before anything else. A version with `1:` always wins over one without it, even if the date is older. So pacman thought my firmware from March was newer than the one from November, and it never updated it.

It turns out the CachyOS installer had put in a firmware package with that `1:`. Later only Arch's version was around, without the `1:`, so my firmware was stuck. You can see where a package came from with:

```bash
pacman -Qi linux-firmware | grep -E 'Version|Packager|Install Date'
grep 'linux-firmware' /var/log/pacman.log | head
```

The fix is to install the repo version by name, once. Pacman calls it a "downgrade", but the files are actually newer. After that, normal updates work again.

```bash
sudo pacman -S linux-firmware linux-firmware-amdgpu linux-firmware-atheros linux-firmware-broadcom linux-firmware-cirrus linux-firmware-intel linux-firmware-mediatek linux-firmware-nvidia linux-firmware-other linux-firmware-radeon linux-firmware-realtek linux-firmware-whence
```

It also added two new firmware packages that had been split off since March (`linux-firmware-amd` and `linux-firmware-ti`). The new firmware loads on the next boot.

---

## 3. "module not found: 'nvidia'" errors

These showed up every time a kernel was updated:

```text
==> Starting build: '7.2.9-arch1-1'
==> ERROR: module not found: 'nvidia'
==> WARNING: errors were encountered during the build. The image may not be complete.
```

CachyOS's hardware tool (`chwd`) tells every kernel to load the NVIDIA driver at boot:

```bash
cat /etc/mkinitcpio.conf.d/10-chwd.conf
# MODULES+=(nvidia nvidia_modeset nvidia_uvm nvidia_drm)
```

My two CachyOS kernels come with the NVIDIA driver. The plain Arch `linux` kernel didn't, so its build failed. It had been failing since I installed the system. This counts how many times:

```bash
grep -c "module not found: 'nvidia'" /var/log/pacman.log
```

To see which kernels have the driver:

```bash
for k in /usr/lib/modules/*/; do echo "$k $(find "$k" -name 'nvidia.ko*' | head -1)"; done
```

I never booted the plain kernel, and the LTS kernel was already there as a backup, so I removed it (next section). The other option is to install `nvidia-open-dkms` so that kernel gets the driver too.

---

## 4. Removing a kernel another package needs

```bash
pacman -Qi linux | grep 'Required By'
# Required By : acpi_call  virtualbox-guest-utils
```

Do a dry run first. `--print` only shows what would happen:

```bash
pacman -R --print linux
# :: removing linux breaks dependency 'linux' required by acpi_call
```

`acpi_call` was built only for the plain kernel, and my fan control tool (`nbfc-linux`) needs it. That also meant it had never worked on the CachyOS kernel I actually use:

```bash
pacman -Ql acpi_call | grep '\.ko'
# /usr/lib/modules/7.2.9-arch1-1/extramodules/acpi_call.ko.zst
```

`virtualbox-guest-utils` was fine, because the CachyOS kernel provides what it needs too.

The fix is to swap `acpi_call` for `acpi_call-dkms`, which builds itself for every kernel you have. Then remove the kernel:

```bash
sudo pacman -S acpi_call-dkms && sudo pacman -Rns linux
```

Say y when pacman asks to remove the old `acpi_call`. Afterwards, check:

```bash
dkms status                 # acpi_call is built for each kernel you kept
ls /boot /usr/lib/modules   # the plain kernel's files are gone
```

The boot menu (GRUB) updates by itself.

---

## Before rebooting after a big update

- `cachy-update -s` shows services that need a restart.
- `cachy-update` offers to sort out `.pacnew` files at the end. Do it.
- If the kernel and the NVIDIA driver both changed, reboot once at the end, not halfway.

## See also

- [Laptop Fan Control with NBFC](laptop-fan-control-nbfc.md): swapping in `acpi_call-dkms` is what got my fan control working again
- [Arch Wiki: System maintenance](https://wiki.archlinux.org/title/System_maintenance)
- [Arch Wiki: Partial upgrades are unsupported](https://wiki.archlinux.org/title/System_maintenance#Partial_upgrades_are_unsupported)

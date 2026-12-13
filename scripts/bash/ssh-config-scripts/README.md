# SSH Configuration Scripts

Bash scripts for SSH access to my servers and VMs.

One sets up my PC so my server access key is used automatically. The other runs on a new VM, authorizes that key for every user, and hardens the SSH server.

## Contents

| Script | Runs on | Purpose |
|---|---|---|
| `configure-ssh-client.sh` | My PC | Sets up `~/.ssh/config` so `id_serveracess` is used for every host except the Git hosts |
| `configure-ssh-server.sh` | A new VM, as root | Adds the public key to root and every login user, then hardens `sshd` |

## Requirements

- Bash
- OpenSSH (the server script installs the OpenSSH server if it's missing, with `apt-get`, `dnf`, or `pacman`)
- systemd on the VM, to reload the SSH service
- An existing SSH key pair for server access

Expected SSH keys on the PC:

```text
~/.ssh/id_serveracess
~/.ssh/id_serveracess.pub
```

If the key doesn't exist yet, create it first, for example:

```bash
ssh-keygen -t ed25519 -f ~/.ssh/id_serveracess -C "server access"
```

## Usage

### 1. On the PC (once per machine)

Copy the key pair to `~/.ssh`, then run:

```bash
./configure-ssh-client.sh
```

It fixes the key permissions and writes its own block in `~/.ssh/config`, marked with `BEGIN/END SYSADMIN-NOTES SERVER ACCESS CONFIG`:

```text
Host * !github.com !git.wyrmnet.link
    IdentityFile ~/.ssh/id_serveracess
    IdentitiesOnly yes
    AddKeysToAgent yes
    ServerAliveInterval 60
    ServerAliveCountMax 3
```

- `ssh user@host` then uses `id_serveracess` for any host, with no `-i` needed.
- `github.com` and `git.wyrmnet.link` are left out, so Git keeps using `id_gitauth` from the [Git config scripts](../git-config-scripts/). The list is the `EXCLUDED_HOSTS` variable at the top of the script.
- `IdentitiesOnly yes` means ssh only offers this key, not every key in the agent, so servers don't count other keys as failed tries.
- The block goes at the end of the file. ssh uses the first value it finds for most settings, so a `Host` block of your own higher up, for a server that needs a different user or port, still wins. `IdentityFile` is the exception: ssh collects every match, so a host with its own key gets that key and `id_serveracess`.
- Running it again replaces the block instead of duplicating it. Anything outside the block is kept.

### 2. On a new VM

The script never contains a key: you always give it yours. That keeps it safe for anyone to run, since it can't quietly give someone else access to your VM.

#### One command from the PC (recommended)

Add this function to `~/.zshrc` or `~/.bashrc` on the PC:

```bash
vm-setup() {
    ssh -t "$1" "curl -fsSL https://raw.githubusercontent.com/shoganaich/sysadmin-notes/refs/heads/main/scripts/bash/ssh-config-scripts/configure-ssh-server.sh | sudo bash -s -- '$(cat ~/.ssh/id_serveracess.pub)'"
}
```

Then, for each new VM:

1. Open a session in a second terminal with `ssh user@vm` (with the password) and leave it open. It's your way back in if something goes wrong.
2. Run the setup:

   ```bash
   vm-setup user@vm
   ```

   It logs in with the password, downloads the script on the VM, and runs it with `sudo`. `$(cat ...)` runs on the PC, so only the public key is sent. `-t` lets `sudo` ask for its password.
3. Check that the key works and passwords are refused:

   ```bash
   ssh user@vm
   ssh -o PubkeyAuthentication=no -o PreferredAuthentications=password user@vm
   ```

   The first should log in without a password. The second should fail with `Permission denied (publickey)`.

- If you log in as root, drop the `sudo`.
- Minimal images without `curl`: use `wget -qO-` in its place.
- This runs whatever is on `main` at the time, as root. For a fixed version, put a commit hash in place of `refs/heads/main`.
- Through a pipe the script can't ask you to paste the key, because its input is the script itself. Always pass the key as the argument, as the function does.

#### From inside the VM

If you're already logged in to the VM, run the script from there, with your public key between the quotes. On the PC, `cat ~/.ssh/id_serveracess.pub` prints it to copy:

```bash
curl -fsSL https://raw.githubusercontent.com/shoganaich/sysadmin-notes/refs/heads/main/scripts/bash/ssh-config-scripts/configure-ssh-server.sh | sudo bash -s -- 'ssh-ed25519 AAAA... your-key-comment'
```

Keep that session open, and check the key from the PC in a new terminal, as in step 3 above, before you log out.

#### By hand

Copy the script and the public key over while the VM still accepts passwords, then run it as root:

```bash
scp configure-ssh-server.sh ~/.ssh/id_serveracess.pub user@vm:
ssh -t user@vm 'sudo ./configure-ssh-server.sh id_serveracess.pub'
```

The key can also be given as text, or pasted when the script asks for it:

```bash
sudo ./configure-ssh-server.sh "ssh-ed25519 AAAA... server access"
sudo ./configure-ssh-server.sh
```

Then, **with that session still open**, check from the PC that the key works:

```bash
ssh user@vm
```

If it fails, fix it from the open session. Once passwords are off, a closed session can mean using the VM console to get back in.

## What `configure-ssh-server.sh` does

1. Checks that it's running as root and that the key is a valid public key (it refuses a private key).
2. Installs the OpenSSH server if it's missing.
3. Adds the key to `~/.ssh/authorized_keys` for root and every login user: a UID of at least `UID_MIN` from `/etc/login.defs` (usually 1000), a real login shell, and an existing home directory. System accounts and `nobody` are skipped. The key isn't added twice, other keys in the file are kept, and the folder and file get `700`/`600` permissions and the user as owner.
4. Stops without hardening if no user got the key, so it can't lock you out.
5. Makes sure `/etc/ssh/sshd_config` reads `/etc/ssh/sshd_config.d/*.conf` before its other settings. Debian, Ubuntu, and Fedora already do. If the line is missing, as on some Arch installs, it's added at the top and the original is backed up next to it.
6. Writes the hardening to `/etc/ssh/sshd_config.d/00-sysadmin-notes-hardening.conf`.
7. Tests the config with `sshd -t`. If it fails, the changes are undone and the running SSH server isn't touched.
8. Checks with `sshd -T` that the settings are really in effect, and warns if another file sets them first.
9. Enables and reloads the SSH service (`ssh` on Debian and Ubuntu, `sshd` on Fedora and Arch). Open sessions stay connected.

Running it again is safe: the key isn't added twice and the hardening file is replaced.

## Hardening settings

| Setting | Value | Why |
|---|---|---|
| `PubkeyAuthentication` | `yes` | Log in with keys |
| `PasswordAuthentication` | `no` | No passwords, so password guessing can't work |
| `KbdInteractiveAuthentication` | `no` | Closes the other way of asking for a password |
| `PermitEmptyPasswords` | `no` | Never accept an account with no password |
| `PermitRootLogin` | `prohibit-password` | Root can log in with a key, never a password |
| `MaxAuthTries` | `3` | Fewer tries per connection |
| `LoginGraceTime` | `30` | 30 seconds to finish logging in, instead of 2 minutes |
| `ClientAliveInterval` / `ClientAliveCountMax` | `300` / `2` | Drop connections that stopped answering after about 10 minutes |
| `X11Forwarding` | `no` | A server doesn't need graphical forwarding |

## Notes

- **Why the file starts with `00-`:** sshd uses the first value it finds for each setting, and reads drop-ins in name order. Cloud images often ship `50-cloud-init.conf` with `PasswordAuthentication yes`, which would win over a file named later in the alphabet.
- **Root login:** to block root completely, set `PERMIT_ROOT_LOGIN="no"` at the top of the script. Only do that when another user has `sudo`, or the console is the only way in as root.
- **To undo the hardening:** delete the drop-in and reload the service:

  ```bash
  sudo rm /etc/ssh/sshd_config.d/00-sysadmin-notes-hardening.conf
  sudo systemctl reload ssh    # sshd on Fedora and Arch
  ```

- The SSH port isn't changed. A different port mostly cuts log noise, and needs the firewall, SELinux on Fedora, and the PC's `~/.ssh/config` changed with it.
- Users created after the script ran don't get the key. Run it again to add it.

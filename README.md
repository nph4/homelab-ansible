# ansible

Home-lab Ansible playbooks, loosely based on techno-tim's [launchpad](https://github.com/techno-tim/launchpad) repo. No roles, collections, or lint/test tooling — just an inventory, standalone playbooks, and templates.

## Usage

`ansible.cfg` sets the inventory, so run from the repo root:

```sh
ansible-playbook playbooks/<playbook>.yml
ansible-playbook playbooks/<playbook>.yml --check --diff   # dry run
ansible-playbook playbooks/<playbook>.yml --limit <host>   # single host
ansible-playbook playbooks/<playbook>.yml --syntax-check
ansible-inventory --graph                                  # verify group parsing
```

## Authentication

Every host is managed as a dedicated `ansible` user: SSH key only, passwordless sudo via `/etc/sudoers.d/ansible`, so no `-k`/`-K`. Plays set `become: true` themselves; nothing enables it from the inventory.

The control node is the `ansible` container on nelson-nuc (Homelab-IaC `stacks/nelson-nuc/ansible`), which replaces the old Pi (`ansible.lan`). Its private key lives on nelson-nuc in `~/containers/ansible/ssh/` (bind-mounted as the container's `/root/.ssh`, with `known_hosts`); the public key is committed as `files/ansible_rsa.pub`. It's RSA-4096, not Ed25519, because NIST deprecated elliptic curves under 384 bits on 2026-12-30; RSA is a stopgap until OpenSSH has post-quantum signatures (NIST deprecates it after 2028). The router's `Ansible` user has the same key, added by hand (`/user ssh-keys import`). `authorized_keys` restricts it with `from="192.168.88.101"` (container traffic is NATed to nelson-nuc's LAN IP), so the key doesn't work from anywhere else. nelson-nuc itself overrides this with `automation_key_from` in the inventory, since the container reaches its own host from its Docker network.

New hosts are set up once with `playbooks/bootstrap.yml`, run as an existing account from a machine that can already log in:

```sh
ansible-playbook playbooks/bootstrap.yml -l <host> -e ansible_user=<existing user> -K
```

On Ubuntu 26.04+ (e.g. kirks-bar), `sudo` is sudo-rs, and the bootstrap fails with `Timeout (12s) waiting for privilege escalation prompt` because Ansible doesn't see its password prompt. Add `-e ansible_become_exe=sudo.ws` to use the original sudo, which Ubuntu still ships. Only the bootstrap needs this: afterwards the `ansible` user's sudo is passwordless, so there's no prompt.

If a server on the LAN is on the tailnet, it needs `tailscale set --accept-routes=false`. (Roaming clients like the laptop are the exception: they keep it on, see the Homelab-IaC README.) nelson-nuc advertises the LAN as a subnet route, and a LAN host that accepts it replies to LAN connections through Tailscale, so the control container's SSH times out (kirks-bar hit this).

## Inventory

`inventory/hosts` is an INI inventory. `[all:vars]` defaults every host to user `ansible` and `python3`.

| Group | Hosts | Purpose |
|---|---|---|
| `pis` | Pi-hole boxes | `pihole-update.yml`, `pihole-backup.yml`, `pihole-harden.yml`, `pihole-stage.yml`, `pihole-install.yml`, `updates.yml`, `tailscale.yml` |
| `ubuntu` | nelson-nuc, quark-vm, kirks-bar | `updates.yml` (also reboots on an NVIDIA driver mismatch), `tailscale.yml` |
| `komodo_periphery` | docker hosts running a standalone Periphery (kirks-bar) | `komodo-periphery.yml` |
| `docker` | quark-vm, plus children `komodo_periphery`, `nvidia` | `docker.yml` |
| `nvidia` | docker hosts with an NVIDIA GPU (kirks-bar) | `nvidia.yml` |
| `nas_remount_restart` | hosts with containers binding `/mnt/nas` subdirectories (nelson-nuc, quark-vm, kirks-bar) | `nas-remount-restart.yml` |
| `nas_smb_block` | Docker hosts whose containers are blocked from the NAS's SMB ports (nelson-nuc, quark-vm, kirks-bar) | `nas-smb-block.yml` |
| `docker_prune` | Docker hosts with the weekly cleanup (nelson-nuc, quark-vm, kirks-bar) | `docker-prune.yml` |
| `smart_alerts` | hosts that email about failing disks (nelson-nuc, quark-vm, kirks-bar) | `smart-alerts.yml` |
| `nut` | `nut_server` (nelson-nuc, which has the UPS's USB cable) and `nut_client` (quark-vm, kirks-bar, the Pi) | `nut.yml` |
| `db_backup` | docker hosts with database containers to back up (nelson-nuc, quark-vm, kirks-bar) | `db-backup.yml` |
| `router_backup` | the host that backs up the MikroTik router over SSH (nelson-nuc) | `router-backup.yml` |
| `router` | the MikroTik router itself (`router.lan`), over `network_cli`; not a Linux host, so `bootstrap.yml` and `timezone.yml` exclude it | `router-update.yml` |
| `secrets_backup` | hosts with host-only secret files, listed per host in `secrets_backup_paths` (nelson-nuc, quark-vm, kirks-bar) | `secrets-backup.yml` |

`quark-vm` is a physical machine (since 2026-12-28; the name is from when it was a Proxmox VM on `quarks`, which no longer exists).

## Playbooks

| Playbook | Targets | What it does |
|---|---|---|
| `bootstrap.yml` | `-l <host>` | One-time creation of the `ansible` user (see Authentication). |
| `updates.yml` | `ubuntu`, `pis` | apt dist-upgrade, reboot if required. |
| `pihole-update.yml` | `pis` | Updates Pi-hole now and schedules it weekly (Mondays 03:00). |
| `timezone.yml` | all hosts except `router` | Sets the timezone and configures timesyncd. |
| `docker.yml` | `docker` | Installs Docker + compose v2 and adds `docker_user` to the docker group. |
| `komodo-periphery.yml` | `komodo_periphery` | Deploys a standalone Komodo Periphery agent. |
| `nvidia.yml` | `nvidia` | Installs the NVIDIA driver + container toolkit so containers can use the GPU. |
| `tailscale.yml` | `ubuntu`, `pis` | Points Tailscale's apt source at each host's release (a release upgrade disables it) and installs the latest Tailscale. 1.106+ on both ends gives post-quantum key exchange. Restarts tailscaled; run with `--limit` one host at a time. |
| `nas-remount-restart.yml` | `nas_remount_restart` | Restarts the host's `nas_restart_containers` whenever `/mnt/nas` mounts. |
| `nas-smb-block.yml` | `nas_smb_block` | Blocks containers from the NAS's SMB ports (139/445). |
| `smart-alerts.yml` | `smart_alerts` | Emails when a disk is failing (`smartd`, sent through Cloudflare with `msmtp`). |
| `docker-prune.yml` | `docker_prune` | Weekly removal of stopped containers, untagged images, unused networks, build cache and unnamed volumes. |
| `nut.yml` | `nut` | Shuts the homelab down in order when the UPS runs on battery. `nut_dry_run` is on by default: it only logs. |
| `db-backup.yml` | `db_backup` | Nightly dumps of labeled database containers (and labeled upload directories) to the NAS. |
| `pihole-backup.yml` | `pis` | Nightly Pi-hole Teleporter export to the NAS. |
| `router-backup.yml` | `router_backup` | Nightly MikroTik router export + binary backup to the NAS. |
| `router-update.yml` | `router` | Updates RouterOS, then the RouterBOOT firmware, rebooting after each. By hand only: each reboot drops the LAN for about a minute. |
| `release-watch.yml` | `release_watch` | Weekly check for an upstream release containing a change we're waiting on; alerts through Uptime Kuma. |
| `secrets-backup.yml` | `secrets_backup` | Nightly age-encrypted tar of each host's `secrets_backup_paths` to the NAS. |
| `ssh-host-keys.yml` | all hosts except `router` | SSH servers present only their RSA host key, not Ed25519 or ECDSA P-256. |
| `pihole-harden.yml` | `pis` | SSH key-only login, disables unneeded desktop services, locks unused accounts, daily security updates. |
| `pihole-stage.yml` | `pis` | Before reflashing the Pi-hole Pi: copies its Tailscale state and NAS credentials to the control node. |
| `pihole-install.yml` | `pis` | Sets up a freshly flashed Pi-hole Pi: NAS mount, Tailscale (old identity), Pi-hole from the latest Teleporter export. |

### Push monitor URLs

`db-backup.yml`, `secrets-backup.yml`, `pihole-backup.yml`, `router-backup.yml` and `release-watch.yml` read their Uptime Kuma push URLs from `/etc/ansible/secrets/push_urls.yml` on the control node (mode 600; host path `/home/nelson/containers/ansible/data/secrets/`, in nelson-nuc's nightly secrets backup). They're not in Git because this repo is public and each URL holds a token. The file is keyed by inventory hostname, then playbook, with the URL without its query string:

```yaml
push_urls:
  nelson-nuc.lan:
    db_backup: "https://kuma.example/api/push/<token>"
    secrets_backup: ""   # no monitor
```

A host or playbook without an entry fails the run before its cron file is touched. After adding a host or resetting a token in Kuma, update this file and rerun the playbook. Each host has its own monitor per job (`db-backup quark-vm`, `secrets-backup kirks-bar`, ...): on a shared one, one host's `up` hides another's failure. In Kuma, save the monitor after resetting its token, or the old one stays active.

### nas-remount-restart.yml

A container that binds a subdirectory of the NAS share (e.g. `/mnt/nas/media/Books`) keeps whatever was there when it started: the empty mount point if the share wasn't mounted yet, or the old mount after a remount. `rslave` doesn't help, since the remount happens at `/mnt/nas`, above the bind. The playbook installs `nas-remount-restart.service`, `WantedBy=mnt-nas.mount`, which runs `docker restart` on the host's `nas_restart_containers` (container names, set per host in the inventory) each time the share mounts. Installing it restarts nothing.

### nas-smb-block.yml

Installs `nas-smb-block.service`, which rejects TCP 139/445 from Docker bridge networks to the NAS (`nas_smb_block_ip`). It's there because TrueNAS CORE's Samba no longer gets security fixes, and a hacked container could otherwise attack it. The rule is in the `DOCKER-USER` chain and is reapplied whenever Docker starts. It only sees forwarded traffic, so the host's own `/mnt/nas` mount, and containers that bind it, aren't affected; neither are tailnet clients using nelson-nuc's subnet route. A container with `network_mode: host` isn't covered, and one that needs to speak SMB to the NAS itself won't work. Undo with `systemctl disable --now nas-smb-block`.

### nut.yml

Orderly shutdown on battery, with [NUT](https://networkupstools.org/). The UPS (CyberPower CP1500PFCLCD) is connected by USB to nelson-nuc, which serves its status on `192.168.88.101:3493` to the other machines. The main switch must be on battery too, or they can't hear it.

| On battery for | What happens |
|---|---|
| under 5 min | Nothing. If the power returns, the timers are cancelled |
| 5 min | nelson-nuc commits to a full shutdown: it stops Docker and unmounts the NAS. quark-vm and kirks-bar power off 15 s later |
| 8 min | nelson-nuc tells everything still on (the NAS and the Pi) to shut down |
| once they're off the network | nelson-nuc powers off, and the UPS cuts its outlets about a minute later. They come back when the power does |

If the UPS reports a low battery first, every machine is told to shut down at once.

- **After 5 min it doesn't stop, even if the power returns.** Some machines are already off by then, and only cutting and restoring the outlets starts them again. This is why the clients' `nut_shutdown_after` must be higher than nelson-nuc's.
- **The outlets stay on if any machine in `nut_wait_for` still answers pings after `nut_wait_max` (3 min)**, so a NAS that is still writing isn't cut off. Machines that did shut down then need their power button.
- **Docker is stopped, not the containers:** a container stopped by hand stays stopped after the next boot.
- Each server and the NAS needs its BIOS set to power on after a power loss.

**Passwords** are in `/etc/ansible/secrets/nut.yml` on the control node (mode 600; host path as for *Push monitor URLs*), `nut_primary_password` and `nut_secondary_password`: letters and digits only, 16 or more (`openssl rand -hex 16`).

**The NAS** isn't managed here. In TrueNAS, *Services → UPS*: mode *Slave*, identifier `ups`, remote host `192.168.88.101`, port `3493`, monitor user `secondary`, its password, shutdown mode *UPS reaches low battery* (nelson-nuc's signal counts as that, so the NAS needs no timer of its own), *Start Automatically* on.

**Dry run and going live.** With `nut_dry_run: true` the timers run and log what they would do (`journalctl -t nut-shutdown`), and nothing shuts down. One exception: on a real low battery NUT itself signals the NAS, which does shut down. After that, restart `nut-server` on nelson-nuc and `nut-monitor` on every host, since NUT stops monitoring once it has signalled a shutdown. To test, unplug the UPS from the wall for 6 minutes. Then set `nut_dry_run: false`, rerun the playbook, and unplug it again for a real shutdown. Check that:

- the order is right, and the NAS is off before the outlets go off;
- the outlets stay off while the UPS is still unplugged. NUT's manual says some CyberPower models switch them back on after `ondelay` regardless; if this one does, set `offdelay` to 0;
- everything starts when the power returns.

Status: `upsc ups` on nelson-nuc (`upsc ups@192.168.88.101` elsewhere); `upsc -c ups` lists the connected machines. Before working on the UPS or its USB cable, stop `nut-monitor` on every host.

### docker-prune.yml

Installs `/usr/local/sbin/docker-prune` and `/etc/cron.d/docker-prune` (Sundays 03:15). The script runs `docker system prune -f` and `docker volume prune -f`: stopped containers, unused networks, untagged images, build cache, and unused **unnamed** volumes. **Unused named volumes are never deleted**, only listed in the log (`/var/log/docker-prune.log`), because one can be real data left behind by a renamed stack. Look inside before removing one with `docker volume rm`. Don't add `-a` to the volume prune: it includes named volumes.

A stopped container is removed first, so its unnamed volumes go in the same run. Data worth keeping belongs in a named volume or a bind mount. There's no Uptime Kuma monitor; the exit status is non-zero if a step failed. Run `sudo docker-prune` to test.

### db-backup.yml

Installs `/usr/local/sbin/db-backup` and `/etc/cron.d/db-backup` (00:30 daily: before 01:00, since DST changeovers skip or repeat 01:00–03:00, and before CrashPlan's 03:00 scan of the share). The script backs up running containers by label, set in the Homelab-IaC compose files:

- `homelab.backup.postgres=true`: `pg_dumpall` as the container's `$POSTGRES_USER`, checked for the end-of-dump marker.
- `homelab.backup.mysql=true`: `mariadb-dump --all-databases --single-transaction` as root, using the container's `$MARIADB_ROOT_PASSWORD` (official `mariadb` image), checked for the `-- Dump completed` marker.
- `homelab.backup.sqlite=/path/a.db,/path/b.db`: SQLite's online `.backup` of each path (paths inside the container, which must be on a bind mount or volume), checked with `PRAGMA quick_check`. It waits up to 10 s for an app's write lock (`.timeout`) instead of failing with `database is locked`. It runs as the file's owner, so any `-wal`/`-shm` files it creates aren't root-owned. It opens the database read-only, so it can't delete a running app's `-wal` file (Home Assistant loses its file locks when its own backup reads the database).
- `homelab.backup.files=/path/dir,/path/dir2`: a `tar.gz` of each directory (paths inside the container, on a bind mount or volume), for files an app keeps outside its database, such as uploads. Archive paths start at the directory's own name.
- `homelab.backup.latest=/path/dir`: a `tar.gz` of only the newest dated folder (`YYYY-MM-DD_HH-MM-SS`) in a directory where the app writes its own dumps. It fails if that folder has no `COMPLETE` file or is over 26 h old. Used by Komodo's Core (`/backups`), whose own dump runs at 00:15; its `Stats.gz` (CPU/disk history) isn't included.

Dumps are gzipped into `/mnt/nas/backups/db/<host>/<YYYY-MM-DD>/`, keeping the newest 14 days (`db_backup_keep`). If `/mnt/nas` isn't mounted, the script exits without writing anything. The log is `/var/log/db-backup.log`, and the exit status is non-zero if any dump failed. An Uptime Kuma push monitor alerts on failures or missed runs (see *Push monitor URLs*). Run `sudo db-backup` on a host to test.

Restore: `zcat <c>.sql.gz | docker exec -i <c> psql -U <user> -d postgres` into a fresh (empty-volume) container. For MariaDB, `zcat <c>.sql.gz | docker exec -i <c> sh -c 'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" mariadb -uroot'`. For SQLite, stop the app and replace the file with the gunzipped copy, removing any `-wal`/`-shm` next to it. For files, stop the app and `tar -xzf` the archive into the directory's parent. For Komodo, see BookStack's *Restore from the nightly backups*: it also needs `encryption.key` and `core.key` from the secrets backup.

### Secrets backups (secrets-backup.yml)

Each night at 00:40, `/usr/local/sbin/secrets-backup` tars the host's `secrets_backup_paths` (inventory; absolute paths or globs, rendered to `/etc/secrets-backup/paths`) and pipes the tar straight into `age`, encrypting it to the public key(s) in `secrets_backup_recipients`. The output is `/mnt/nas/backups/secrets/<host>/secrets_<YYYY-MM-DD>.tar.age`, keeping the newest 30 (`secrets_backup_keep`). No plaintext is written to disk. **The private key is on no homelab host** (it's in the password manager), so the NAS, CrashPlan and the other hosts only ever see ciphertext. A listed path that's missing fails the run (non-zero exit, `down` push) but the rest is still backed up. If a file changes while it's being read, the archive is retried up to twice. When a new host-only secret is added, add its path to the inventory and rerun the playbook. On quark-vm the list includes CrashPlan's identity and settings (not its cache, and not `conf/tmp`, hence the `[!t]*` glob), so a rebuilt host can continue as the same CrashPlan device. The log is `/var/log/secrets-backup.log`. It pushes to Uptime Kuma like `db-backup`. Run `sudo secrets-backup` to test.

Restore, on a machine with the private key in `key.txt`: `age -d -i key.txt secrets_<date>.tar.age | tar -tvf -` to list, or `| tar -xf - -C <dir>` to extract (archive paths are relative to `/`). To change keys, add the new public key to `secrets_backup_recipients`, rerun the playbook, and remove the old one once you no longer need the older archives.

### Rebuilding the Pi-hole Pi (pihole-stage.yml, pihole-install.yml)

The new card is flashed with Raspberry Pi OS Lite and given hand-written cloud-init files on its boot partition (not in Git): `network-config` with the static `192.168.88.34`, and `user-data` with the `pi` and `ansible` users and the old Pi's SSH host keys, so nothing sees a changed host key. Then:

1. With the **old** card still running: `ansible-playbook playbooks/pihole-stage.yml`. It copies `tailscaled.state` and `/etc/cifs-credentials` to `/etc/ansible/secrets/pihole/` on the control node (mode 600; host path `/home/nelson/containers/ansible/data/secrets/pihole/`) and takes a fresh Teleporter export.
2. Power off, swap the card, boot. The secondary Pi-hole on quark-vm answers DNS meanwhile.
3. `ansible-playbook playbooks/pihole-install.yml`. It deletes `user-data` from the boot partition, checks the host key is the old one, mounts the NAS, installs Tailscale with the old node's state (same node and IP; never boot both cards at once), installs Pi-hole unattended (seeding `pihole.toml` from the newest Teleporter export makes the installer treat it as an update, so no dialogs), imports the export, rebuilds gravity, and checks that Pi-hole answers.
4. `pihole-update.yml`, `pihole-backup.yml`, `timezone.yml`, `updates.yml`, then `pihole-harden.yml` once the Pi is confirmed reachable (it makes SSH key-only and removes cloud-init's `50-cloud-init.conf` drop-in) and `ssh-host-keys.yml`.

### pihole-harden.yml

For the Pi-hole Pi, which runs a Raspberry Pi OS desktop image. It authorizes `pihole_pi_keys` for `pi` (the keys of nelson-nuc, framework and nelson-desktop, `files/*_id_rsa.pub`), turns off SSH password and root login (`/etc/ssh/sshd_config.d/10-harden.conf`), stops and disables VNC, CUPS, Bluetooth, ModemManager, triggerhappy and avahi (masks `colord`), locks `pihole_locked_users` (`riker`: password locked and account expired; `usermod -U -e '' riker` undoes it), removes the GitHub CLI and its apt repo, and turns on `unattended-upgrades` for Debian security updates (daily, no automatic reboot; full upgrades and kernel reboots stay with `updates.yml`). `-e pihole_harden_reboot=true` reboots at the end, which means about a minute without LAN DNS.

With passwords off, `ssh-copy-id` from a new host can't log in. Add the key from a host that already has one (`ssh-copy-id -f -i newhost.pub pi@pihole.lan`), or add it to `pihole_pi_keys` and rerun.

### ssh-host-keys.yml

Adds `/etc/ssh/sshd_config.d/20-rsa-host-key.conf`, so sshd offers only the existing RSA-3072 host key, for the same reason as the RSA control key (see Authentication). It checks the config before reloading, then checks what's offered, one host at a time, stopping at the first failure.

**Before running it on a host, put that host's RSA key in every client's `known_hosts`**, including the control container's (`/root/.ssh/known_hosts`). A client that only has the Ed25519 key refuses to connect. To test a client first: `ssh -o HostKeyAlgorithms=rsa-sha2-512 <host>`.

The Ed25519 and ECDSA key files stay in place. To undo it, delete the drop-in and run `sudo systemctl reload ssh`. Tailscale SSH (nelson-nuc) runs its own SSH server and ignores this.

### pihole-backup.yml

Installs `/usr/local/sbin/pihole-backup` and `/etc/cron.d/pihole-backup` (00:45 daily, for the same reasons as `db-backup`). The script runs `pihole-FTL --teleporter` in a temp directory, checks the zip (integrity, and that it contains `pihole.toml`), and copies it to `/mnt/nas/backups/pihole/` (`pihole_backup_dest`), keeping the newest 30 (`pihole_backup_keep`). A Teleporter export holds `pihole.toml` (all settings, local DNS and CNAME records), `gravity.db` (adlists, allow/deny lists, groups, clients) and `/etc/hosts`; it doesn't include the query history. Needs `/mnt/nas` mounted on the Pi; if it isn't, the script exits without writing anything. Log, exit status and `pihole_backup_push_url` work like `db-backup`. Run `sudo pihole-backup` to test.

Restore: Pi-hole web UI > Settings > Teleporter > Import, or `sudo pihole-FTL --teleporter <zip>` on the Pi.

### router-backup.yml

The router (MikroTik hEX, `router.lan`) can't write to the NAS itself, so this installs `/usr/local/sbin/router-backup` and `/etc/cron.d/router-backup` (00:50 daily, for the same reasons as `db-backup`) on nelson-nuc. The script SSHes to the router as **`Ansible`** (RouterOS user names are case-sensitive; group `full`, allowed only from `192.168.88.101`) with the control container's key, read from its host bind mount (`/home/nelson/containers/ansible/ssh/`, root-only, along with the `known_hosts` that pins the router's host key). Each run writes two files to `/mnt/nas/backups/router/` (`router_backup_dest`), keeping the newest 30 of each (`router_backup_keep`):

- `router_<date>.rsc`: `/export show-sensitive`, checked for its header and an `/ip address` section. Plain text, so it diffs well and restores onto any RouterOS device (paste it, or `/import`). It has no user passwords.
- `router_<date>.backup`: `/system backup save dont-encrypt=yes`, checked for the unencrypted-backup header. A full backup, users and passwords included, but only restorable onto this router model (*Files* > upload, then `/system backup load`). It's unencrypted, like the database dumps next to it.

The binary backup is saved on the router's flash first (16 MiB, about 3.6 MiB free) and deleted there after it's copied, also when a run fails. Needs `/mnt/nas` mounted on nelson-nuc; if it isn't, the script exits without writing anything. Log (`/var/log/router-backup.log`), exit status and `router_backup_push_url` work like `db-backup`. Run `sudo router-backup` to test.

### router-update.yml

Updates the RouterOS packages from the router's current update channel, then the RouterBOOT firmware that came with them, rebooting after each. If both are current it changes nothing. Before any change it runs `router-backup` on nelson-nuc, and stops if that fails. `--check` only reports the installed and available versions.

Each reboot drops the whole LAN for about a minute, so don't run it from the web terminal: losing that connection can kill the run. SSH to nelson-nuc and run it inside `tmux`, with `docker exec -it ansible ansible-playbook ...`. If a run is interrupted anyway, rerun it, and it continues with whatever is still needed.

It connects as `Ansible` with the control container's key, using the `community.routeros` collection over SSH, so the router's `api`/`api-ssl` services stay off. The collection is part of the `ansible` package, but the SSH connection also needs `ansible-pylibssh` in the control container's image (Homelab-IaC `stacks/nelson-nuc/ansible/Dockerfile`).

### smart-alerts.yml

`smartd` checks each disk every 30 minutes and runs self-tests: a short one daily at 04:00, a long one Saturdays at 05:00. Alerts go through `/usr/local/sbin/smartd-mail` and `msmtp` to Cloudflare Email Sending, from `<host>@notify.nelsonhickman.com`. `journalctl -t smartd-mail` shows each one as `sent` or `FAILED`.

The token and the address aren't in this public repo: they're in `/etc/ansible/secrets/smtp.yml` on the control node (`smtp_password`, `alert_mail_to`), and the play copies them to root-only files on the host. The address must be a verified destination in Cloudflare. It's the token other services share, so after rotating it, update that file and rerun the playbook.

Send a test mail with `-e smart_alerts_test=true`.

### docker.yml

`docker_user` is `CHANGEME` in `[docker:vars]` until the host's account exists; set it per host. The play refuses the placeholder or a missing account.

Fresh hosts get Docker's official apt repo (like nelson-nuc). Hosts that already have Docker keep their engine and only get the matching compose plugin — `docker-compose-plugin` for docker-ce, Ubuntu's `docker-compose-v2` for docker.io — since swapping engines would stop running containers.

### komodo-periphery.yml

Runs Periphery as `docker_user` (compose project in that user's `~/containers/komodo-periphery`), connecting outbound to Komodo Core on nelson-nuc at its LAN address (`komodo_core_address`, `192.168.88.101:9120`). Imports `docker.yml` first.

- First run on a host needs a privileged onboarding key created in Core: `-e komodo_onboarding_key=<key>`. Later runs don't; delete the key in Core once onboarding succeeds. Onboarding state is detected from `core.pub` in the `keys` volume.
- `komodo_version` must match Core.
- Set `komodo_mount_containers_dir=true` on the host in the inventory (as on kirks-bar) when a stack uses an absolute-path `env_file`/`secrets` under `~/containers`. It mounts that directory read-only into Periphery, whose `docker compose` runs inside its own container and can't otherwise read the file. Don't add it to the play's `vars:`, which would override the inventory.
- Periphery runs with `security_opt: [apparmor=unconfined]` (since 2026-12-16): it bind-mounts the host `/proc`, and under Docker's `docker-default` profile every stats poll was denied `ptrace read` on host processes, flooding the journal. Periphery holds the Docker socket anyway. nelson-nuc's and quark-vm's Periphery (not managed here) have the same setting.
- Never target nelson-nuc — its Periphery is part of the Core compose project.

Background lives in the Homelab-IaC repo's `Komodo-PoC.md` / `Komodo-Migration.md`.

Renovate (run daily from `nph4/Homelab-IaC`, rules in this repo's `renovate.json`) opens a PR when Komodo has a new version. Merging it only changes `komodo_version`; the upgrade itself is by hand, following the checklist in the PR.

### nvidia.yml

Installs the headless NVIDIA driver (`nvidia_driver_branch`, default `580-server`, the last branch that supports Pascal cards like kirks-bar's Quadro P1000) with Canonical's prebuilt kernel modules instead of DKMS. It also blacklists nouveau, installs `nvidia-container-toolkit` from NVIDIA's apt repo, and registers the `nvidia` runtime with Docker. The first run reboots the host to load the driver, then checks `nvidia-smi` on the host and in a container. Imports `docker.yml` first.

Kernel and NVIDIA packages are excluded from unattended-upgrades (`/etc/apt/apt.conf.d/51unattended-upgrades-nvidia`), so they only move when `updates.yml` runs. A driver upgrade breaks NVML until reboot (`Driver/library version mismatch`), and a new kernel installed without its nvidia module boots with no driver. `updates.yml` reboots on a driver mismatch as well as on `reboot-required`. The driver isn't `apt-mark hold`: each kernel's module package requires the matching driver version, so a hold would block kernel updates.

### release-watch.yml

Installs `/usr/local/sbin/release-watch` and `/etc/cron.d/release-watch` on nelson-nuc (Mondays 09:15). The script asks GitHub's API for `release_watch_repo`'s latest release. While it's still `release_watch_baseline`, or a newer release whose `release_watch_file` doesn't contain `release_watch_pattern`, it pushes `up` to `release_watch_push_url`; once the pattern is in the release, it pushes `down`, which is the alert. If GitHub can't be reached it pushes nothing and exits non-zero, so the Kuma monitor (Push type, heartbeat interval 8 days, 691200 s) alerts on the missed heartbeat instead. The log is `/var/log/release-watch.log`. Run `sudo release-watch` with the variables from the cron file to test.

Currently watching `nextcloud/user_oidc` for `httpclient.allowlocal` (on `main` since 2026-11-22, not in v8.13.0), which Nextcloud's OIDC login through Authelia is waiting on. When that's done, rerun with `-e release_watch_state=absent` and delete the Kuma monitor.

## To do

- **Later: router config as code**, managing firewall, services, DHCP reservations and DNS settings from a playbook. Do this only after the hardening listed in BookStack (*MikroTik router (host)*), and with a rollback plan, since a bad push can lock you out of the router.

## Layout

- `inventory/hosts` — the inventory.
- `playbooks/` — one playbook per task; each targets a group via `hosts:`.
- `files/` — static files for playbooks; `ansible_rsa.pub` is the control container's public key.
- `templates/` — Jinja templates, referenced from playbooks with paths relative to the playbook dir (e.g. `src=../templates/timesyncd.conf`). `timesyncd.conf` points NTP at the local server `192.168.88.101`, falling back to `time.cloudflare.com`.

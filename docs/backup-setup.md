# Backup Setup — `monoserver`

> Last updated: 2026-12-13
> Host: `monoserver-desktop-nixos` (`10.0.0.167` / `10.0.0.37`, Tailscale `100.111.83.106`)
> Tool: **BorgBackup 1.4.5** via NixOS `services.borgbackup.jobs.data`

This document describes the backup job that runs on the NixOS server. It was already configured before the Cloudflare work; this is documentation only — no backup settings were changed.

---

## 1. Summary

| Item | Value |
|---|---|
| Tool | BorgBackup `1.4.5` |
| NixOS option | `services.borgbackup.jobs.data` |
| Schedule | **Daily at 03:00** local time (`America/New_York`) |
| Timer | `borgbackup-job-data.timer` (`Persistent=false`) |
| Service | `borgbackup-job-data.service` (runs as `root`) |
| Repository | `/backup/borg` |
| Repository ID | `1ec5ca72474187d54c8b850fbb88b88d33f7b87209006e634e8572c4dc74c25c` |
| Encryption | **None** (`--encryption none`) |
| Compression | `auto,zstd` |
| Sources | `/data`, `/home/monoserver/.config/nixos` |
| Excludes | `/data/lost+found` |
| Retention | daily 7 · weekly 4 · monthly 6, then `compact` |
| Current archives | 12 |
| Deduplicated repo size | ~129 GB (1.62 TB original) |
| Disk usage | 121 GB of 458 GB (`28%` on `/backup`) |
| Last successful run | 2026-12-13 03:02 EST |
| Repository health | SMART overall-health: **PASSED** |

---

## 2. Architecture

```
/data  (Kingston 447G SSD) ──┐
  ├─ immich/        123 GB    │
  ├─ immich-data/   3.6 GB    ├──► borg create ──► /backup/borg
  └─ kavita/        4 MB      │                    (ST500DM002 465G HDD)
                              │
~/.config/nixos ──────────────┘
```

The backup destination is a **separate physical disk** from the data disk, but it is **on the same machine** (not offsite).

---

## 3. Configuration

From `hosts/monoserver/desktop/configuration.nix`:

```nix
fileSystems."/backup" = {
  device = "/dev/disk/by-uuid/95964b97-1f1b-432e-8859-b2653f1cf5f4";
  fsType = "ext4";
  options = [
    "defaults"
    "nofail"
    "noatime"
    "x-systemd.device-timeout=10s"
  ];
};

services.borgbackup.jobs.data = {
  paths = [
    "/data"
    "/home/monoserver/.config/nixos"
  ];
  exclude = [ "/data/lost+found" ];
  repo = "/backup/borg";
  encryption.mode = "none";
  compression = "auto,zstd";
  startAt = "03:00";
  preHook = "${pkgs.util-linux}/bin/mountpoint -q /backup";
  prune.keep = {
    daily = 7;
    weekly = 4;
    monthly = 6;
  };
};
```

### Generated systemd units

`borgbackup-job-data.service`

- `RequiresMountsFor=/backup/borg` — the repo mount must be available.
- `preHook`: `mountpoint -q /backup` — **aborts before writing** if the backup disk isn't mounted.
- Runs as `root:root`.
- Hardening: `ProtectSystem=strict`, `PrivateTmp=true`, writable paths limited to:
  - `/root/.config/borg`
  - `/root/.cache/borg`
  - `/backup/borg`
- Low priority: `IOSchedulingClass=idle`, `CPUSchedulingPolicy=idle`.
- `BORG_REPO=/backup/borg`.

`borgbackup-job-data.timer`

- `OnCalendar=03:00` (daily).
- `Persistent=false` — **missed runs are not caught up**. If the machine is off at 03:00, that day is skipped.

---

## 4. What the job actually does

The generated start script runs, in order:

1. **Mount check**
   ```
   mountpoint -q /backup
   ```
   Fails the job if the backup disk is not mounted (protects against writing to `/`).

2. **Init if missing**
   ```
   borg init --encryption none
   ```

3. **Create archive**
   ```
   borg create --compression auto,zstd \
     --exclude-from <excludefile> \
     ::monoserver-desktop-nixos-data-<timestamp> \
     /data /home/monoserver/.config/nixos
   ```
   The archive is created with a `.failed` suffix and **renamed only after success**.

4. **Prune**
   ```
   borg prune \
     --keep-daily=7 --keep-weekly=4 --keep-monthly=6 \
     --glob-archives 'monoserver-desktop-nixos-data*'
   ```

5. **Compact**
   ```
   borg compact
   ```

---

## 5. Storage layout

From `lsblk` / `df`:

| Device | Size | Model | Mount | Used |
|---|---|---|---|---|
| `nvme0n1` | 238.5 G | Samsung PM961 | `/`, `/boot` | 81 G |
| `sdc` | 447.1 G | Kingston SA400S37480G | `/data` | 126 G |
| `sdb` | 476.9 G | SanDisk SD7SB7S512G1001 | `/storage` | ~empty |
| `sda` | 465.8 G | **ST500DM002** (HDD) | `/backup` | 121 G |
| `//10.0.0.92/T7` | 1.9 T | LibreELEC SMB share | `/mnt/monkibox` | 1.3 T |

Notes:

- `/backup` is the magnetic HDD; the `hdd-spindown` service (`hdparm -B 127 -S 240`) lets it idle down, and `smartd` monitors it (`-n standby -a`).
- `/storage` is currently essentially empty and is **not** part of the backup.
- `/mnt/monkibox` is a CIFS mount to the LibreELEC box and is **not** part of the backup.

---

## 6. Repository layout

```
/backup/borg/
├── config           (root, 0600)
├── data/            (root, 0700)
├── index.<N>
├── hints.<N>
├── integrity.<N>
└── README
```

- `borg info` → `Encrypted: No`.
- Cache: `/root/.cache/borg/1ec5ca72…`
- Security dir: `/root/.config/borg/security/1ec5ca72…`

### Current archives (12)

```
monoserver-desktop-nixos-data-2026-11-21T18:10:29
monoserver-desktop-nixos-data-2026-11-22T03:00:02
monoserver-desktop-nixos-data-2026-11-29T03:00:04
monoserver-desktop-nixos-data-2026-11-30T03:00:03
monoserver-desktop-nixos-data-2026-12-06T03:00:03
monoserver-desktop-nixos-data-2026-12-07T03:00:03
monoserver-desktop-nixos-data-2026-12-08T03:00:03
monoserver-desktop-nixos-data-2026-12-09T03:00:02
monoserver-desktop-nixos-data-2026-12-10T03:00:00
monoserver-desktop-nixos-data-2026-12-11T03:00:08
monoserver-desktop-nixos-data-2026-12-12T03:00:01
monoserver-desktop-nixos-data-2026-12-13T03:00:02
```

Older dailies are intentionally pruned; the gaps reflect the 7-daily / 4-weekly / 6-monthly retention policy.

`borg info` summary:

```
All archives:   Original 1.62 TB · Compressed 1.59 TB · Deduplicated 128.96 GB
Chunk index:    140,266 unique chunks / 1,786,556 total chunks
```

---

## 7. Coverage — what is and isn't backed up

### Backed up

- `/data/immich` — Immich photo/video library (`123 G`)
- `/data/immich-data` — Immich generated data (`3.6 G`)
- `/data/kavita` — Kavita library/metadata (`4 M`)
- `/home/monoserver/.config/nixos` — NixOS flake/config

### Not backed up (important)

| Path | Size | Why it matters |
|---|---|---|
| `/var/lib/postgresql` | ~890 M | **Immich database** (photos are backed up, DB is not) |
| `/var/lib/jellyfin` | ~1.8 G | Jellyfin config/metadata |
| `/var/lib/private/cryptpad` | ~20 M | CryptPad documents/data |
| `/home/monoserver` (rest) | — | Only `.config/nixos` is included |
| `/storage` | ~0 | Currently empty |
| `/mnt/monkibox` | 1.3 T used | LibreELEC SMB share, not a backup target |
| Nix store | — | Rebuildable from the flake |
| Docker volumes | none | Docker is not currently used for persistent data |

If the goal is full application recovery, consider adding:

- A `pg_dump` of the Immich database before the Borg run.
- `/var/lib/jellyfin` and `/var/lib/private/cryptpad` (or their configs).
- Any important files under `/home/monoserver` outside `.config/nixos`.

---

## 8. Restore

All commands run as root with the repo set (no passphrase because encryption is `none`):

```bash
export BORG_REPO=/backup/borg
```

### List archives

```bash
sudo BORG_REPO=/backup/borg borg list
```

### Inspect an archive

```bash
sudo BORG_REPO=/backup/borg borg list ::monoserver-desktop-nixos-data-2026-12-13T03:00:02 | head
```

Paths are stored **without** the leading slash (`data/immich/...`, `home/monoserver/.config/nixos/...`).

### Extract everything to a scratch directory

```bash
sudo mkdir -p /tmp/restore
cd /tmp/restore
sudo BORG_REPO=/backup/borg borg extract ::monoserver-desktop-nixos-data-2026-12-13T03:00:02
```

### Extract a single path

```bash
cd /tmp/restore
sudo BORG_REPO=/backup/borg borg extract \
  ::monoserver-desktop-nixos-data-2026-12-13T03:00:02 \
  data/immich/<path>
```

### Restore the NixOS config

```bash
cd /tmp/restore
sudo BORG_REPO=/backup/borg borg extract \
  ::monoserver-desktop-nixos-data-2026-12-13T03:00:02 \
  home/monoserver/.config/nixos
# then copy back /home/monoserver/.config/nixos and run nixos-rebuild
```

### Verify repository integrity

```bash
sudo BORG_REPO=/backup/borg borg check
```

This can take a while on a 129 GB repo.

### Mount an archive (optional)

```bash
sudo mkdir -p /mnt/borg
sudo BORG_REPO=/backup/borg borg mount ::monoserver-desktop-nixos-data-2026-12-13T03:00:02 /mnt/borg
sudo umount /mnt/borg
```

Requires FUSE support (`borg mount`).

> **Immich caveat:** restoring `/data/immich` restores the media files, but the Immich database lives in PostgreSQL (`/var/lib/postgresql`) and is **not** in the Borg archive. A full Immich restore needs a separate database dump/restore.

---

## 9. Operations

### Check status / next run

```bash
systemctl status borgbackup-job-data.timer --no-pager
systemctl list-timers --all | grep borg
```

### Run a backup now

```bash
sudo systemctl start borgbackup-job-data.service
sudo journalctl -u borgbackup-job-data.service -f
```

### Recent runs

```bash
sudo journalctl -u borgbackup-job-data.service -n 50 --no-pager
```

### Repository info / archives

```bash
sudo BORG_REPO=/backup/borg borg info
sudo BORG_REPO=/backup/borg borg list --short
```

### Disk usage

```bash
df -h /backup
sudo du -sh /backup/borg
```

### Freshness check (last archive date)

```bash
sudo BORG_REPO=/backup/borg borg list --short | tail -1
```

---

## 10. Risks and maintenance notes

- **Unencrypted repository.** Anyone with root or physical access to the host or the `/backup` disk can read all backed-up data. If that matters, switch to an encrypted mode (e.g. `repokey-blake2`) and store the passphrase securely — this requires re-initializing the repo (new repo, new archives; old repo can be kept until the new one is verified).
- **Same-host backup.** Disk failure, theft, fire, or compromise of the host can destroy both the source and the backup. Add a second copy offsite or to another machine/NAS for real disaster recovery. The LibreELEC `T7` share (`1.3 T` used) is currently **not** a backup target.
- **Aggressive retention.** With 7 daily / 4 weekly / 6 monthly, deleted or changed files can age out within days/weeks. Increase retention or add a second repo if you need longer history.
- **Coverage gaps.** PostgreSQL (Immich DB), Jellyfin, CryptPad, and most of `/home/monoserver` are not backed up (see §7).
- **`Persistent=false`.** A missed 03:00 run (host off/suspended) is skipped until the next day.
- **Mount safety.** `nofail` lets the system boot without the backup disk; `RequiresMountsFor` + `preHook` stop the job rather than writing to `/`.
- **Hardware.** `/backup` is a 500 GB magnetic HDD (`ST500DM002`), SMART-monitored by `smartd`, with idle spin-down via `hdd-spindown`. Watch SMART as it ages; the repo + 129 GB fits comfortably in 458 GB (314 GB free).

---

## 11. Files and units

| Item | Location |
|---|---|
| NixOS config | `hosts/monoserver/desktop/configuration.nix` |
| Service | `/etc/systemd/system/borgbackup-job-data.service` (generated) |
| Timer | `/etc/systemd/system/borgbackup-job-data.timer` (generated) |
| Repository | `/backup/borg` |
| Borg cache | `/root/.cache/borg/1ec5ca72…` |
| Borg security dir | `/root/.config/borg/security/1ec5ca72…` |
| Binary | `/run/current-system/sw/bin/borg` |

---

## 12. Change log

- **2026-11-21** — Repository initialized; first archive at 18:10; daily 03:00 timer active.
- **2026-12-13** — Documented current state (no configuration changes).

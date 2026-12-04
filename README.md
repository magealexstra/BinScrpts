# BinScrpts

Personal Linux maintenance and automation scripts. Each script lives in its own folder.

## Scripts

### UpdateAll
- `update_all.sh` - runs system updates across package managers (apt, flatpak, snap, npm globals, Claude Code) with per-step failure handling and a sudo keepalive. Usage: `update-all`.
- `update_base.sh` - checks for and applies firmware/BIOS updates through `fwupdmgr`. A restart is needed for BIOS/UEFI updates to apply. Usage: `update-base`.

### UpdateAntigravity
`update_antigravity.sh` - updates the Google Antigravity desktop client (from the update manifest) and the Antigravity CLI (`agy`). Old versions are moved to the trash directory. Usage: `update-antigravity`.

### HealthCheck
`healthcheck.sh` - desktop and server health report: uptime, CPU, GPU (rocm-smi), thermals, local and network drives, BTRFS errors, network, Docker, Ollama and failed systemd units, plus UPS power (when NUT is installed) and the Gluetun VPN tunnel (when a `gluetun` container exists). Usage: `healthcheck [-q|--quick] [-h|--help]`.

### HeadsetRestart
`headset-restart` - escalating PipeWire audio reset for the headset: soft (card profile cycle), wp (restart WirePlumber), full (restart PipeWire and bounce Chromium/Electron audio services). Each run logs a pre-reset snapshot. Usage: `headset-restart [--all | --soft | --wp | --full]`.

### ToggleSunshine
`toggle_sunshine.sh` - starts or stops the Sunshine game-stream systemd user service and shows a desktop notification.

### ElegooSlicerCache
`clear_elegoo_slicer_cache.sh` - clears Elegoo Slicer recent files, network caches, locks and logs while keeping printer, profile and filament settings. Usage: `elegooclear [--dry-run] [-y|--yes] [-h|--help]`.

### AmdGpu
Run as root, then reboot.
- `harden-amdgpu.sh` - rewrites the GRUB kernel command line with parameters that guard against AMDGPU pageflip timeouts.
- `harden-amdgpu-mes.sh` - disables the AMDGPU Micro-Engine Scheduler (MES) for compute stability.

### Backup
`Backup.sh` - rsync-based file backup with progress bar, exclude patterns, dry-run and optional YAML config (requires `yq`). Usage: `Backup/Backup.sh [-c FILE] [-e PATTERN] [-d] [-v] [-o OPTION] SOURCE DEST`.

### Aegis (server)
UPS power-loss protocol built on NUT. Run `sudo Aegis/install-aegis.sh` to install NUT, deploy the saved NUT configs, copy the scripts to `/usr/local/bin`, copy `.env` to `/etc/verdant/binscrpts.env`, and register the systemd units.
- `aegis-sentinel.sh` - at boot, waits for the external media drive (by UUID) before letting the mount and Docker continue.
- `aegis-siege.sh` / `aegis-resume.sh` - on battery: stop Docker and unmount the external drives; on power return: remount and restart Docker.
- `aegis-monitor.sh`, `upssched-cmd.sh`, `*.template` - battery monitor daemon, NUT timer hooks and config templates.

### VpnHeartbeat (server)
`vpn_heartbeat.sh` - runs inside the `netshoot` container on the Gluetun network; pings public resolvers and pushes a heartbeat to Uptime Kuma every 2 minutes. Writes the exit-IP info to `$STATE_DIR/logs/vpn_status.json`.

### ArchiveBackup (server)
`archive_backup.sh` - nightly backup to the BTRFS vault drive, run as root by `archive-backup.timer` (midnight America/Chicago, catches up after downtime). Steps:
1. `pg_dumpall` of each container in `BACKUP_PG_CONTAINERS`.
2. Online backup of every SQLite database under AppData.
3. rsync mirrors of AppData, `HEIMR_DIR`, `/etc`, `/usr/local/bin` and crontabs into `Backups/Latest/`.
4. A read-only snapshot of `Backups/` (which must be a subvolume) into `.snapshots/`, pruned after `BACKUP_SNAPSHOT_KEEP_DAYS`.

Aborts if the vault or a source is not mounted. Logs PASS or FAIL per step, exits non-zero on any failure, and pushes `BACKUP_KUMA_PUSH_URL` only on a full pass. Install with:

    sudo install -m 644 ArchiveBackup/archive-backup.service ArchiveBackup/archive-backup.timer /etc/systemd/system/
    sudo systemctl daemon-reload && sudo systemctl enable --now archive-backup.timer

Restore: copy from `Backups/Latest/` (or a dated snapshot) back into place; for databases prefer the files under `Latest/Dumps/`.

### LidarrRelogin (server)
`lidarr_relogin.sh` - restarts the `lidarr` container whenever `gluetun` or `qbittorrent` has started more recently than Lidarr. Lidarr 3.1 has no qBittorrent API-key option, so after a gluetun stack restart (for example a nightly Watchtower update) it keeps a stale session and floods qBittorrent with new ones until restarted. Run every 15 minutes by `lidarr-relogin.timer`; a no-op unless a restart is needed. `--dry-run` reports without restarting. No configuration. Install with:

    sudo install -m 644 LidarrRelogin/lidarr-relogin.service LidarrRelogin/lidarr-relogin.timer /etc/systemd/system/
    sudo systemctl daemon-reload && sudo systemctl enable --now lidarr-relogin.timer

Remove it once Lidarr can authenticate to qBittorrent with an API key.

### IcarusRestart (server)
`icarus_restart.sh` - keeps the Icarus dedicated server container fresh and on Steam's current build, never while anyone is playing. It asks the server for its player count with a Steam query before it touches anything. Two modes:

- No arguments, run at 02:00 by `icarus-restart.timer`: with players on it does nothing; when the server is empty, or does not answer at all, it runs `docker compose up -d --force-recreate` for that one service. The restart clears the memory and tick-rate drift of a long-running Unreal server, lets the image update the game, and applies anything staged in the compose file.
- `--update-only`, run at half past every hour by `icarus-update.timer`: compares the installed build with Steam's public build (`api.steamcmd.net`) and, when they differ and the server is empty, runs the image's updater in place. It does nothing when the build is current, when the lookup fails, or while the container is starting.

Both modes finish by checking the installed build. The image's updater can fail and leave the server running the old build while reporting healthy: steamcmd asks for the manifest of the installed build, and Steam answers 'Access Denied' for a build it has replaced. The script then moves `appmanifest_<appid>.acf` to the `_temp_trash` of the drive it is on and runs the updater again, which verifies the existing files and downloads only what changed. If the build is still stale after that it exits 1, so the systemd unit shows as failed.

`--dry-run` reports without restarting or updating. Requires `ICARUS_COMPOSE_FILE` in `.env`. Optional: `ICARUS_SERVICE`, `ICARUS_CONTAINER`, `ICARUS_QUERY_HOST`, `ICARUS_QUERY_PORT`, `ICARUS_GAME_DIR` (host folder mounted at `/opt/icarus`), `ICARUS_STEAM_APP_ID`, `ICARUS_GAME_BRANCH`, `ICARUS_TRASH_DIR`, `ICARUS_UPDATE_WAIT_SECS`. Install with:

    sudo install -m 644 IcarusRestart/icarus-restart.service IcarusRestart/icarus-restart.timer IcarusRestart/icarus-update.service IcarusRestart/icarus-update.timer /etc/systemd/system/
    sudo systemctl daemon-reload && sudo systemctl enable --now icarus-restart.timer icarus-update.timer

## Configuration

Machine-specific values (install paths, trash and backup folders, log file, drive mounts, network interface) are read from a gitignored `.env` in the repo root. Copy `.env.example` to `.env` and adjust it. Every variable is optional; scripts fall back to `$HOME`-relative defaults. The server scripts (Aegis, VpnHeartbeat, ArchiveBackup) are the exception: their variables are required and the script exits naming any that are missing. Scripts resolve the `.env` from their real path, so it works through symlinks.

## Installation

Symlink the scripts you want into `~/.local/bin`, for example:

    ln -sfn "$PWD/UpdateAll/update_all.sh" ~/.local/bin/update-all
    ln -sfn "$PWD/UpdateAll/update_base.sh" ~/.local/bin/update-base
    ln -sfn "$PWD/UpdateAntigravity/update_antigravity.sh" ~/.local/bin/update-antigravity
    ln -sfn "$PWD/HealthCheck/healthcheck.sh" ~/.local/bin/healthcheck
    ln -sfn "$PWD/HeadsetRestart/headset-restart" ~/.local/bin/headset-restart
    ln -sfn "$PWD/ElegooSlicerCache/clear_elegoo_slicer_cache.sh" ~/.local/bin/elegooclear

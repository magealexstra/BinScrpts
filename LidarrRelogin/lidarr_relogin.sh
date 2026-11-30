#!/usr/bin/env bash
# Restart Lidarr whenever the gluetun stack (gluetun or qbittorrent) has started more recently than Lidarr.
# Lidarr 3.1 authenticates to qBittorrent with a cookie + Basic auth and has no API-key option; after a gluetun
# stack restart it keeps sending the stale cookie and spawns ~180 qBit WebUI sessions per hour until restarted.
# Runs from lidarr-relogin.timer every 15 minutes; it is a no-op unless a restart is actually needed.
# Usage: lidarr_relogin.sh [--dry-run]
set -euo pipefail
DRY=0; [[ "${1:-}" == "--dry-run" ]] && DRY=1

started() { docker inspect -f '{{.State.StartedAt}}' "$1" 2>/dev/null | xargs -I{} date -d {} +%s 2>/dev/null || echo 0; }
running() { [[ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" == "true" ]]; }

running lidarr || { echo "lidarr not running; nothing to do"; exit 0; }
L=$(started lidarr); G=$(started gluetun); Q=$(started qbittorrent)
NEWEST=$(( G > Q ? G : Q ))

if (( NEWEST > L )); then
    echo "gluetun stack started $(date -d @"$NEWEST" '+%F %T') after lidarr ($(date -d @"$L" '+%F %T')); restarting lidarr"
    if (( DRY == 0 )); then
        running qbittorrent || { echo "qbittorrent not running yet; will retry next run"; exit 0; }
        docker restart lidarr >/dev/null && echo "lidarr restarted"
    else
        echo "(dry run, not restarting)"
    fi
else
    echo "lidarr is newer than the gluetun stack; nothing to do"
fi

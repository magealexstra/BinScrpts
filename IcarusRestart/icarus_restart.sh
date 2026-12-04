#!/usr/bin/env bash
# Keeps the Icarus dedicated server container fresh and on Steam's current build, never while anyone is playing.
#
# Default mode (icarus-restart.timer, nightly): recreate the container from its compose file. An Unreal
# dedicated server loses tick rate and gains memory over long uptime, the image only updates the game on a
# container start, and settings staged in the compose (environment, health check, labels) take effect on a
# recreate. A no-op when players are connected; restarts when the server is empty or does not answer at all.
#
# --update-only (icarus-update.timer, hourly): compare the installed build with Steam's public build and, when
# they differ and the server is empty, run the image's updater in place. No recreate, nothing when up to date.
#
# Both modes end by checking that the installed build is Steam's current one. The image's updater can fail
# without anyone noticing: steamcmd asks Steam for the manifest of the build that is installed, to work out a
# patch, Steam answers 'Access Denied' for a build it has replaced, and the server starts on the old build and
# reports healthy. The repair is to move the Steam app manifest aside, so steamcmd treats the files as a fresh
# install, verifies them and downloads only what changed. A build that is still stale after the repair exits 1.
#
# Usage: icarus_restart.sh [--update-only] [--dry-run]
set -euo pipefail
DRY=0; UPDATE_ONLY=0
for a in "$@"; do
    case "$a" in
        --dry-run) DRY=1 ;;
        --update-only) UPDATE_ONLY=1 ;;
        *) echo "unknown argument: $a"; exit 2 ;;
    esac
done

# Load machine-specific settings from the repo-root .env (resolved through symlinks)
_ENV_FILE="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../.env"
if [ -f "$_ENV_FILE" ]; then set -a; . "$_ENV_FILE"; set +a; fi

COMPOSE_FILE="${ICARUS_COMPOSE_FILE:?set ICARUS_COMPOSE_FILE in .env}"
SERVICE="${ICARUS_SERVICE:-icarus}"
CONTAINER="${ICARUS_CONTAINER:-$SERVICE}"
QUERY_HOST="${ICARUS_QUERY_HOST:-127.0.0.1}"
QUERY_PORT="${ICARUS_QUERY_PORT:-27015}"
# Host folder mounted at /opt/icarus in the container: holds current_version and server/steamapps.
GAME_DIR="${ICARUS_GAME_DIR:-/DATA/AppData/icarus/game}"
APP_ID="${ICARUS_STEAM_APP_ID:-2089300}"
BRANCH="${ICARUS_GAME_BRANCH:-public}"
# Seconds to wait for a container start or an update to finish (a full download is about 10 GB).
WAIT_SECS="${ICARUS_UPDATE_WAIT_SECS:-2400}"

[[ -f "$COMPOSE_FILE" ]] || { echo "compose file not found: $COMPOSE_FILE"; exit 1; }

# One run at a time: the nightly restart and the hourly check must not overlap. The lock is taken on the
# compose file itself, read-only: a lock file in /run/lock made by one user cannot be opened by another, root
# included (fs.protected_regular), which would break a manual run beside the timers.
exec 9<"$COMPOSE_FILE"
flock -n 9 || { echo "another run holds the lock on $COMPOSE_FILE; skipping"; exit 0; }

# Player count from a Steam A2S_INFO query. Prints a number, or "none" when the server does not answer.
players() {
    python3 - "$QUERY_HOST" "$QUERY_PORT" <<'PY'
import socket, sys
host, port = sys.argv[1], int(sys.argv[2])
q = b"\xff\xff\xff\xffTSource Engine Query\x00"
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.settimeout(5)
try:
    s.sendto(q, (host, port))
    d = s.recv(4096)
    if d[4:5] == b"A":                      # challenge: repeat the query with the token
        s.sendto(q + d[5:9], (host, port))
        d = s.recv(4096)
    # header(4) type(1) protocol(1), then four null-terminated strings, appid(2), players(1)
    print(d[6:].split(b"\x00", 4)[4][2])
except Exception:
    print("none")
PY
}

# Build the image last installed. Prints nothing when the file is missing.
installed_build() { tr -d '[:space:]' < "$GAME_DIR/current_version" 2>/dev/null || true; }

# Steam's current build for the branch, from the same lookup the image's updater uses. Prints nothing when the
# lookup fails, so a caller never mistakes an outage for a new build.
latest_build() {
    curl -fsS -m 20 "https://api.steamcmd.net/v1/info/$APP_ID" 2>/dev/null | python3 -c '
import json, sys
try:
    b = json.load(sys.stdin)["data"][sys.argv[1]]["depots"]["branches"][sys.argv[2]]["buildid"]
    print(b if str(b).isdigit() else "")
except Exception:
    print("")
' "$APP_ID" "$BRANCH" || true
}

container_running() { [[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null)" == "true" ]]; }

sup_state() { docker exec "$CONTAINER" supervisorctl status "$1" 2>/dev/null | awk '{print $2}'; }

# Wait until the image has finished starting or updating: the game process is running and the updater is not.
settle() {
    local deadline=$(( SECONDS + WAIT_SECS ))
    while (( SECONDS < deadline )); do
        if [[ "$(sup_state icarus-server)" == "RUNNING" ]] \
            && [[ "$(sup_state icarus-updater)" =~ ^(EXITED|STOPPED)$ ]] \
            && [[ "$(sup_state icarus-bootstrap)" =~ ^(EXITED|STOPPED)$ ]]; then
            return 0
        fi
        sleep 10
    done
    echo "the container did not settle within ${WAIT_SECS}s"
    return 1
}

# Run the image's own updater and wait for it. It does nothing when it believes the build is current.
run_updater() {
    docker exec "$CONTAINER" supervisorctl start icarus-updater >/dev/null
    sleep 5
    settle
}

# Move the Steam app manifest to the trash folder of the drive it is on (never deleted).
shelve_manifest() {
    local acf="$GAME_DIR/server/steamapps/appmanifest_${APP_ID}.acf" trash
    [[ -f "$acf" ]] || { echo "no app manifest at $acf; nothing to move"; return 0; }
    trash="${ICARUS_TRASH_DIR:-$(findmnt -no TARGET -T "$acf")/_temp_trash}/icarus-appmanifest-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$trash"
    mv "$acf" "$trash/"
    echo "moved the app manifest to $trash"
}

# Compare builds; when stale and the server is empty, update, and repair if the plain update does not take.
# $1 = "tried" when a container start has already given the plain updater its turn.
# Returns 0 when current, skipped, or unknown; 1 when the build is still stale after the repair.
ensure_current() {
    local tried="${1:-}" want have n
    want=$(latest_build)
    have=$(installed_build)
    if [[ -z "$want" ]]; then echo "could not read Steam's current build; skipping the build check"; return 0; fi
    if [[ "$have" == "$want" ]]; then echo "build $have is current"; return 0; fi
    echo "installed build ${have:-unknown}, Steam has $want"

    n=$(players)
    if [[ "$n" != "none" ]] && (( n > 0 )); then
        echo "$n player(s) connected; leaving the update for a later run"
        return 0
    fi
    if (( DRY == 1 )); then echo "(dry run, not updating)"; return 0; fi

    if [[ "$tried" != "tried" ]]; then
        echo "running the image's updater"
        run_updater || return 1
        have=$(installed_build)
        if [[ "$have" == "$want" ]]; then echo "updated to build $have"; return 0; fi
        echo "the updater left build ${have:-unknown} in place"
    fi

    echo "repairing: fresh install over the existing files"
    shelve_manifest
    run_updater || return 1
    have=$(installed_build)
    if [[ "$have" == "$want" ]]; then echo "updated to build $have after the repair"; return 0; fi
    echo "still on build ${have:-unknown} after the repair, Steam has $want: see 'docker logs $CONTAINER'"
    return 1
}

if (( UPDATE_ONLY == 1 )); then
    # A stopped or still-starting container is the nightly run's and Autoheal's business, not this one's.
    container_running || { echo "container $CONTAINER is not running; nothing to check"; exit 0; }
    [[ "$(sup_state icarus-server)" == "RUNNING" && "$(sup_state icarus-updater)" =~ ^(EXITED|STOPPED)$ ]] \
        || { echo "container $CONTAINER is starting or updating; nothing to check"; exit 0; }
    ensure_current
    exit $?
fi

N=$(players)
if [[ "$N" == "none" ]]; then
    echo "server does not answer on $QUERY_HOST:$QUERY_PORT; restarting it"
elif (( N > 0 )); then
    echo "$N player(s) connected; skipping tonight's restart"
    exit 0
else
    echo "server is empty; restarting it"
fi

if (( DRY == 1 )); then echo "(dry run, not restarting)"; ensure_current; exit 0; fi
docker compose -f "$COMPOSE_FILE" up -d --force-recreate --no-deps "$SERVICE"
echo "recreated $SERVICE from $COMPOSE_FILE"
sleep 15
settle
ensure_current tried

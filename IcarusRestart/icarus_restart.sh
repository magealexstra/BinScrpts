#!/usr/bin/env bash
# Nightly restart of the Icarus dedicated server container, skipped while anyone is playing.
# An Unreal dedicated server loses tick rate and gains memory over long uptime, and the image only updates the
# game on a container start. The container is recreated from its compose file, so settings staged there
# (environment, health check, labels) take effect on this run.
# Runs from icarus-restart.timer. A no-op when players are connected; restarts when the server is empty or
# does not answer at all.
# Usage: icarus_restart.sh [--dry-run]
set -euo pipefail
DRY=0; [[ "${1:-}" == "--dry-run" ]] && DRY=1

# Load machine-specific settings from the repo-root .env (resolved through symlinks)
_ENV_FILE="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../.env"
if [ -f "$_ENV_FILE" ]; then set -a; . "$_ENV_FILE"; set +a; fi

COMPOSE_FILE="${ICARUS_COMPOSE_FILE:?set ICARUS_COMPOSE_FILE in .env}"
SERVICE="${ICARUS_SERVICE:-icarus}"
QUERY_HOST="${ICARUS_QUERY_HOST:-127.0.0.1}"
QUERY_PORT="${ICARUS_QUERY_PORT:-27015}"

[[ -f "$COMPOSE_FILE" ]] || { echo "compose file not found: $COMPOSE_FILE"; exit 1; }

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

N=$(players)
if [[ "$N" == "none" ]]; then
    echo "server does not answer on $QUERY_HOST:$QUERY_PORT; restarting it"
elif (( N > 0 )); then
    echo "$N player(s) connected; skipping tonight's restart"
    exit 0
else
    echo "server is empty; restarting it"
fi

if (( DRY == 1 )); then echo "(dry run, not restarting)"; exit 0; fi
docker compose -f "$COMPOSE_FILE" up -d --force-recreate --no-deps "$SERVICE"
echo "recreated $SERVICE from $COMPOSE_FILE"

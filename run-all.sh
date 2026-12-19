#!/usr/bin/env bash
# Start every service for local development:
#   backend  Laravel API on BACKEND_HOST:BACKEND_PORT  (php artisan serve)
#   queue    Laravel queue worker                       (php artisan queue:listen)
#   llm      zypherLL HTTP API on LLM_HOST:LLM_PORT     (python main.py serve)
#   metro    Expo / Metro bundler for the Android app   (npx expo start)
#
# Usage:  ./run-all.sh [service ...]     e.g. ./run-all.sh backend llm
# Logs go to logs/<service>.log. Ctrl+C stops everything.
#
# Backend and zypherLL both default to port 8000, so the LLM runs on 8001 here.

set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_DIR="$ROOT/logs"

BACKEND_HOST="${BACKEND_HOST:-0.0.0.0}"   # 0.0.0.0 so a phone on the LAN can reach it
BACKEND_PORT="${BACKEND_PORT:-8000}"
LLM_HOST="${LLM_HOST:-127.0.0.1}"         # set ZYPHER_API_KEY before using 0.0.0.0
LLM_PORT="${LLM_PORT:-8001}"
METRO_PORT="${METRO_PORT:-8081}"
PYTHON="${PYTHON:-python}"

ALL_SERVICES=(backend queue llm metro)
SERVICES=("${@:-${ALL_SERVICES[@]}}")

PIDS=()
NAMES=()

mkdir -p "$LOG_DIR"

start() {
    local name="$1" dir="$2"
    shift 2
    echo "[run-all] starting $name -> logs/$name.log"
    (cd "$dir" && exec "$@") >"$LOG_DIR/$name.log" 2>&1 &
    PIDS+=("$!")
    NAMES+=("$name")
}

stop_all() {
    local rc=$?
    trap - INT TERM EXIT
    echo
    echo "[run-all] stopping..."
    for pid in "${PIDS[@]}"; do
        # On Git Bash, kill only reaches the MSYS wrapper; taskkill /T takes
        # down the native php/python/node tree under it.
        if [ -r "/proc/$pid/winpid" ] && command -v taskkill >/dev/null 2>&1; then
            taskkill //F //T //PID "$(cat "/proc/$pid/winpid" 2>/dev/null)" >/dev/null 2>&1
        fi
        kill "$pid" 2>/dev/null
    done
    wait 2>/dev/null
    echo "[run-all] stopped"
    exit "$rc"
}
trap stop_all INT TERM EXIT

# The backend needs MySQL (backend/.env); it is not started here.
if [[ " ${SERVICES[*]} " =~ " backend " ]] || [[ " ${SERVICES[*]} " =~ " queue " ]]; then
    DB_PORT="$(grep -E '^DB_PORT=' "$ROOT/backend/.env" 2>/dev/null | cut -d= -f2 | tr -d '\r')"
    if ! (exec 3<>"/dev/tcp/127.0.0.1/${DB_PORT:-3306}") 2>/dev/null; then
        echo "[run-all] warning: nothing listening on 127.0.0.1:${DB_PORT:-3306} -- start MySQL first" >&2
    fi
fi

for service in "${SERVICES[@]}"; do
    case "$service" in
        backend)
            start backend "$ROOT/backend" php artisan serve --host="$BACKEND_HOST" --port="$BACKEND_PORT"
            ;;
        queue)
            start queue "$ROOT/backend" php artisan queue:listen --tries=1
            ;;
        llm)
            if [ -x "$ROOT/llm/.venv/Scripts/python" ]; then
                PYTHON="$ROOT/llm/.venv/Scripts/python"
            elif [ -x "$ROOT/llm/.venv/bin/python" ]; then
                PYTHON="$ROOT/llm/.venv/bin/python"
            fi
            start llm "$ROOT/llm" "$PYTHON" main.py serve --host "$LLM_HOST" --port "$LLM_PORT"
            ;;
        metro)
            # The installed dev build looks for Metro on localhost:8082.
            if command -v adb >/dev/null 2>&1; then
                adb reverse tcp:8082 tcp:"$METRO_PORT" >/dev/null 2>&1 \
                    && echo "[run-all] adb reverse tcp:8082 -> $METRO_PORT"
                adb reverse tcp:"$BACKEND_PORT" tcp:"$BACKEND_PORT" >/dev/null 2>&1
            fi
            start metro "$ROOT/android" npx expo start --dev-client --port "$METRO_PORT"
            ;;
        *)
            echo "[run-all] unknown service '$service' (choose from: ${ALL_SERVICES[*]})" >&2
            exit 1
            ;;
    esac
done

echo
echo "[run-all] backend  http://$BACKEND_HOST:$BACKEND_PORT"
echo "[run-all] llm      http://$LLM_HOST:$LLM_PORT/health"
echo "[run-all] metro    http://localhost:$METRO_PORT"
echo "[run-all] tail -f logs/*.log to follow output; Ctrl+C to stop"
echo

# Exit (and stop the rest) as soon as any service dies.
while :; do
    for i in "${!PIDS[@]}"; do
        if ! kill -0 "${PIDS[$i]}" 2>/dev/null; then
            echo "[run-all] ${NAMES[$i]} exited -- see logs/${NAMES[$i]}.log"
            exit 1
        fi
    done
    sleep 2
done

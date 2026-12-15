#!/bin/bash
set -eu
umask 077
cd "${TRIM_APPDEST:?}"
export HOME="${TRIM_PKGVAR:?}"
pidfile="$HOME/flowlens.pid"
running() {
    [[ -r "$pidfile" ]] && read -r pid < "$pidfile" &&
        [[ "$pid" =~ ^[1-9][0-9]*$ ]] && [[ "/proc/$pid/exe" -ef ./flowlens-fnos ]]
}
case "${1:-}" in
    status) running || exit 3 ;;
    start)
        if running; then exit 0; fi
        nohup ./flowlens-fnos </dev/null >"$HOME/service.log" 2>&1 &
        pid=$!
        echo "$pid" > "$pidfile"
        for ((i=0; i<200; i++)); do
            kill -0 "$pid" 2>/dev/null || exit 1
            if running && [[ -S app.sock ]]; then exit 0; fi
            sleep .1
        done
        if running; then kill -TERM "$pid"; fi
        exit 1 ;;
    stop)
        if running; then
            kill -TERM "$pid"
            for ((i=0; i<150; i++)); do
                if ! running; then break; fi
                sleep .1
            done
            if running; then exit 1; fi
        fi
        rm -f -- "$pidfile" ;;
    *) exit 1 ;;
esac

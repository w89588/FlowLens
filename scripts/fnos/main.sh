#!/bin/bash
set -eu
umask 077
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
bin="$(dirname "$(realpath "$0")")/flowlens-fnos"
cd "${TRIM_APPDEST:?}"
export HOME="${TRIM_PKGVAR:?}"
pidfile="$HOME/flowlens.pid"
if (( EUID == 0 )); then
    pidfile=/run/flowlens-fnos.pid
fi
running() {
    [[ -r "$pidfile" ]] && read -r pid < "$pidfile" &&
        [[ "$pid" =~ ^[1-9][0-9]*$ ]] && [[ "/proc/$pid/exe" -ef "$bin" ]]
}
case "${1:-}" in
    status) running || exit 3 ;;
    start)
        if running; then exit 0; fi
        if (( EUID == 0 )); then
            # Only trust the root-managed cmd tree. Open logs as the package
            # account so a data-directory symlink cannot redirect a root write.
            [[ -f "$bin" && ! -L "$bin" && -O "$bin" && -O "${bin%/*}" ]]
            [[ $(id -u flowlens) != 0 ]]
            chgrp flowlens "$bin"
            chmod 750 "$bin"
            chown -h flowlens:flowlens .
            # fnOS can reset the entire data tree to root:root (0700) on
            # upgrade. Restore our private files before dropping privileges.
            # TRIM_PKGVAR itself may be a gateway symlink. Never follow links
            # below it or transfer ownership of a shared hard link.
            (
                cd -P "$HOME"
                chown -h flowlens:flowlens .
                for item in ./FlowLens ./service.log; do
                    [[ -e "$item" ]] || continue
                    find -P "$item" -xdev -uid 0 \( -type d -o \( -type f -links 1 \) \) \
                        -execdir chown -h --from=0 flowlens:flowlens -- {} +
                done
            )
            setcap cap_net_admin=ep "$bin" || echo 'TUN unavailable: setcap failed' >&2
            nohup setpriv --reuid=flowlens --regid=flowlens --clear-groups \
                /bin/bash -c 'exec "$1" >"$HOME/service.log" 2>&1' bash "$bin" </dev/null >/dev/null 2>&1 &
        else
            nohup "$bin" </dev/null >"$HOME/service.log" 2>&1 &
        fi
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

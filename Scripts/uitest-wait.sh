#!/bin/sh
wait_reachable() {
    name=$1 port=$2 pid=${3:-} tries=${4:-50}
    while [ "$tries" -gt 0 ]; do
        nc -z -w 1 127.0.0.1 "$port" 2>/dev/null && return 0
        [ -z "$pid" ] || kill -0 "$pid" 2>/dev/null || break
        tries=$((tries - 1))
        sleep 0.2
    done
    echo "uitest: $name on 127.0.0.1:$port not reachable (firewall or port range?)" >&2
    return 1
}

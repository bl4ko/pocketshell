#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
. Scripts/uitest-wait.sh

tmp=$(mktemp -d -t uitest-test)
srv=
trap '[ -z "$srv" ] || { kill "$srv"; wait "$srv"; } 2>/dev/null || true; rm -rf "$tmp"' EXIT

test_port() {
    if [ -n "${PS_TEST_PORT_RANGE:-}" ]; then
        pick_port
    else
        python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'
    fi
}

port=$(test_port)
if wait_reachable sshd "$port" "" 2 2> "$tmp/err"; then
    echo "closed port reported reachable" >&2
    exit 1
fi
want="uitest: sshd on 127.0.0.1:$port not reachable (firewall or port range?)"
[ "$(cat "$tmp/err")" = "$want" ] || { echo "unexpected message: $(cat "$tmp/err")" >&2; exit 1; }

sleep 0 &
dead=$!
wait "$dead"
if wait_reachable brain "$port" "$dead" 50 2> "$tmp/err"; then
    echo "dead server reported reachable" >&2
    exit 1
fi
grep -q "brain on 127.0.0.1:$port not reachable" "$tmp/err"

lport=0
[ -z "${PS_TEST_PORT_RANGE:-}" ] || lport=$(pick_port "$port")
python3 -I -c '
import signal, socket, sys
s = socket.socket()
s.bind(("127.0.0.1", int(sys.argv[1])))
s.listen(8)
print(s.getsockname()[1], flush=True)
signal.pause()
' "$lport" > "$tmp/port" &
srv=$!
for _ in $(seq 1 50); do [ -s "$tmp/port" ] && break; sleep 0.1; done
wait_reachable sshd "$(cat "$tmp/port")" "$srv" 10

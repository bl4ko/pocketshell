#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d -t test-host)
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/olympus-ios-test" <<'STUB'
#!/bin/sh
set -eu
[ "$IOS_TEST_PIPELINE" = pocketshell ] || exit 1
if [ "$1" = --entry ]; then echo "$STATE"; exit 0; fi
printf '%s\n' "$@" > "$TRACE"
exit 75
STUB
chmod +x "$tmp/olympus-ios-test"
printf '#!/bin/sh\nexit 91\n' > "$tmp/xcrun"
chmod +x "$tmp/xcrun"
mkdir -p "$tmp/test repo/Scripts"
cp Scripts/ci-gate.sh Scripts/uitest.sh Scripts/unittest-ios.sh Scripts/uitest-host.sh "$tmp/test repo/Scripts/"
cd "$tmp/test repo"
export PS_BUILD_DIR="$tmp/build" TMPDIR="$tmp"
export PATH="$tmp:$PATH" TRACE="$tmp/args" STATE=queue PS_TEST_SIM="test phone"

deferred() {
    rc=0
    "$@" || rc=$?
    [ "$rc" = 75 ] || { echo "expected queue deferral, got $rc" >&2; exit 1; }
}

for script in uitest.sh unittest-ios.sh; do
    deferred "$PWD/Scripts/$script" "-only-testing:Some test"
    printf '%s\n' --simulator "test phone" "$PWD/Scripts/$script" "-only-testing:Some test" > "$tmp/want"
    diff -u "$tmp/want" "$TRACE"
done
deferred Scripts/ci-gate.sh
printf '%s\n' --supervise "$PWD/Scripts/ci-gate.sh" > "$tmp/want"
diff -u "$tmp/want" "$TRACE"

. Scripts/uitest-host.sh
STATE=held
unset IOS_SIM_UDID
deferred Scripts/uitest.sh
deferred Scripts/unittest-ios.sh
reserve_test_host --supervise host-only
IOS_SIM_UDID=reserved
reserve_test_host --simulator "test phone" script
check_test_simulator reserved
deferred check_test_simulator other
STATE=disabled
reserve_test_host --supervise script
STATE=unknown
deferred Scripts/ci-gate.sh

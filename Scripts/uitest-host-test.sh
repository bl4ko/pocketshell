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
if [ "$1" = --route ]; then echo "${ROUTE:-}"; exit "${ROUTE_RC:-0}"; fi
printf '%s\n' "$@" > "$TRACE"
exit 75
STUB
chmod +x "$tmp/olympus-ios-test"
printf '#!/bin/sh\nexit 91\n' > "$tmp/xcrun"
chmod +x "$tmp/xcrun"
mkdir -p "$tmp/test repo/Scripts"
cp Scripts/ci-gate.sh Scripts/uitest.sh Scripts/unittest-ios.sh Scripts/uitest-host.sh Scripts/uitest-simulator-only "$tmp/test repo/Scripts/"
cd "$tmp/test repo"
export PS_BUILD_DIR="$tmp/build" TMPDIR="$tmp"
export PATH="$tmp:$PATH" TRACE="$tmp/args" STATE=queue PS_TEST_SIM="test phone"

expect_exit() {
    want=$1
    shift
    rc=0
    "$@" || rc=$?
    [ "$rc" = "$want" ] || { echo "expected exit $want, got $rc" >&2; exit 1; }
}

deferred() { expect_exit 75 "$@"; }

for script in uitest.sh unittest-ios.sh; do
    deferred "$PWD/Scripts/$script" "-only-testing:Some test"
    printf '%s\n' --simulator "test phone" "$PWD/Scripts/$script" "-only-testing:Some test" > "$tmp/want"
    diff -u "$tmp/want" "$TRACE"
done
deferred Scripts/ci-gate.sh
printf '%s\n' --supervise "$PWD/Scripts/ci-gate.sh" > "$tmp/want"
diff -u "$tmp/want" "$TRACE"
deferred Scripts/unittest-ios.sh --catalyst
printf '%s\n' --supervise "$PWD/Scripts/unittest-ios.sh" --catalyst > "$tmp/want"
diff -u "$tmp/want" "$TRACE"

. Scripts/uitest-host.sh
STATE=held
unset IOS_SIM_UDID
deferred Scripts/uitest.sh
deferred Scripts/unittest-ios.sh
reserve_test_host --supervise host-only
export IOS_SIM_UDID=reserved ROUTE=phone
reserve_test_host --simulator "test phone" script
[ "$host_jobs" = 2 ]
REPO=$PWD
setup=-only-testing:pocketshellUITests/SmokeUITests/testAddHostAndRunExecSnippet
if [ ! -s Scripts/uitest-simulator-only ]; then
    deferred Scripts/uitest.sh "$setup"
    printf '%s\n' 'pocketshellUITests/SmokeUITests/testSimulatorOnlyFixture fixture reason' > Scripts/uitest-simulator-only
fi
method=-only-testing:$(head -1 Scripts/uitest-simulator-only | cut -d' ' -f1)
deferred Scripts/unittest-ios.sh
deferred Scripts/unittest-ios.sh "$method"
deferred Scripts/uitest.sh
deferred Scripts/uitest.sh "$setup"
deferred Scripts/uitest.sh -only-testing:pocketshellUITests
deferred Scripts/uitest.sh "$method" -only-testing:pocketshellUITests/SmokeUITests
deferred Scripts/uitest.sh "$method" "${method}Extra"
expect_exit 64 Scripts/uitest.sh -resultBundlePath "$method"
expect_exit 64 Scripts/uitest.sh "$method" -destination id=other
expect_exit 64 Scripts/uitest.sh "$method" -jobs 8
expect_exit 64 Scripts/uitest.sh "$method" -parallel-testing-enabled YES
expect_exit 64 Scripts/uitest.sh "$method" -parallel-testing-worker-count 3
expect_exit 64 check_ui_selection "$method" -jobs 1 -jobs 2
expect_exit 64 check_ui_selection "$method" -parallel-testing-enabled NO -parallel-testing-enabled NO
check_ui_selection "$setup" "$method"
[ "$ui_jobs" = 2 ] && [ "$ui_serial" = NO ] || exit 1
check_ui_selection -jobs 2 -parallel-testing-enabled NO -collect-test-diagnostics never \
    -resultBundlePath "$tmp/result path" "$setup" "$method"
[ -z "$ui_jobs$ui_serial" ]
ROUTE=simulator
check_ui_selection
require_simulator_fallback
expect_exit 64 check_ui_selection -destination id=other
ROUTE_RC=1
export ROUTE_RC
deferred check_ui_selection
deferred require_simulator_fallback
ROUTE_RC=0
ROUTE=
deferred check_ui_selection
deferred require_simulator_fallback
check_test_simulator reserved
deferred check_test_simulator other
STATE=disabled
reserve_test_host --supervise script
[ -z "$host_jobs" ]
check_ui_selection -jobs 8
[ -z "$ui_jobs$ui_serial" ]
STATE=unknown
deferred Scripts/ci-gate.sh

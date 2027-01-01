#!/bin/sh
set -eu

REPO=$(cd "$(dirname "$0")/.." && pwd)
BUILD=${PS_BUILD_DIR:-$REPO/DerivedData}
. "$REPO/Scripts/uitest-host.sh"
if [ "${1:-}" = "--catalyst" ]; then
    shift
    reserve_test_host --supervise "$REPO/Scripts/unittest-ios.sh" --catalyst "$@"
    cd "$REPO/Packages/Core"
    if [ -n "$host_jobs" ]; then set -- -jobs "$host_jobs" -parallel-testing-enabled NO "$@"; fi
    exec xcodebuild test "$@" \
        -scheme Core-Package \
        -destination 'platform=macOS,variant=Mac Catalyst' \
        -derivedDataPath "$BUILD/dd-core-catalyst"
fi
SIM=${PS_TEST_SIM:-iPhone 17 Pro}
reserve_test_host --simulator "$SIM" "$REPO/Scripts/unittest-ios.sh" "$@"
require_simulator_fallback
PICK=$(xcrun simctl list -j devices available | jq -r --arg name "$SIM" --arg os "${PS_TEST_SIM_OS:-}" '
    [.devices | to_entries | sort_by(.key) | reverse[]
        | select(.key | test("SimRuntime\\.iOS-"))
        | select($os == "" or (.key | endswith("iOS-" + ($os | gsub("\\."; "-")))))
        | .value[]]
    | (map(select(.name == $name)) + map(select(.deviceTypeIdentifier | test("\\.iPhone-")))) | .[0] // empty
    | "\(.udid) \(.name)"')
[ -n "$PICK" ] || { echo "no available iPhone simulator" >&2; exit 1; }
UDID=${PICK%% *}
check_test_simulator "$UDID"
[ "${PICK#* }" = "$SIM" ] || echo "PS_TEST_SIM not available, using: ${PICK#* }"
DEST="id=$UDID"
boot_sim() {
    err=$(xcrun simctl bootstatus "$1" -b 2>&1) && return 0
    case "$err" in
        *"NSPOSIXErrorDomain"*4*|*"code 4"*|*"Interrupted system call"*)
            launchctl kickstart -k "user/$(id -u)/com.apple.CoreSimulator.CoreSimulatorService" 2>/dev/null \
                || launchctl kickstart -k "gui/$(id -u)/com.apple.CoreSimulator.CoreSimulatorService" 2>/dev/null \
                || true
            xcrun simctl bootstatus "$1" -b
            return $?
            ;;
    esac
    echo "$err" >&2
    return 1
}
boot_sim "$UDID"
cd "$REPO"

xcodegen generate
status=0
set --
if [ -n "$host_jobs" ]; then set -- -jobs "$host_jobs" -parallel-testing-enabled NO; fi
xcodebuild test "$@" \
    -project pocketshell.xcodeproj \
    -scheme pocketshell \
    -destination "$DEST" \
    -derivedDataPath "$BUILD/dd-app" \
    -only-testing:pocketshellTests || status=1
cd Packages/Core
xcodebuild test "$@" \
    -scheme Core-Package \
    -destination "$DEST" \
    -derivedDataPath "$BUILD/dd-core" \
    || status=1
xcodebuild test "$@" \
    -scheme Core-Package \
    -destination 'platform=macOS,variant=Mac Catalyst' \
    -derivedDataPath "$BUILD/dd-core-catalyst" \
    || status=1
exit $status

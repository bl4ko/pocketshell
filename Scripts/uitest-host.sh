#!/bin/sh

reserve_test_host() {
    host_jobs=
    host_runner=$(command -v olympus-ios-test || printf '%s\n' /usr/local/bin/olympus-ios-test)
    if [ ! -x "$host_runner" ]; then
        [ -z "${OLYMPUS_HOST_FD:-}" ] || return 75
        return 0
    fi
    host_entry=$(IOS_TEST_PIPELINE=pocketshell "$host_runner" --entry) || return 75
    case "$host_entry" in
        disabled) return 0 ;;
        held)
            host_jobs=2
            if [ "$1" = --simulator ] && [ -z "${IOS_SIM_UDID:-}" ]; then
                echo "A simulator test requires a reserved simulator" >&2
                return 75
            fi
            ;;
        queue)
            export IOS_TEST_PIPELINE=pocketshell
            exec "$host_runner" "$@"
            ;;
        *) return 75 ;;
    esac
}

check_test_simulator() {
    if [ -n "${IOS_SIM_UDID:-}" ] && [ "$1" != "$IOS_SIM_UDID" ]; then
        echo "Selected simulator does not match the reservation" >&2
        return 75
    fi
}

require_simulator_fallback() {
    [ -n "$host_jobs" ] || return 0
    destination=$(IOS_TEST_PIPELINE=pocketshell "$host_runner" --route) || return 75
    if [ "$destination" != simulator ]; then
        echo "Use the phone for supported tests. Only Scripts/uitest-simulator-only cases can run here." >&2
        return 75
    fi
}

check_ui_selection() {
    ui_jobs=$host_jobs
    ui_serial=
    [ -n "$host_jobs" ] || return 0
    ui_serial=NO
    listed=0
    other=0
    while [ "$#" -gt 0 ]; do
        case "$1" in
            -jobs)
                [ -n "$ui_jobs" ] || return 64
                case "${2:-}" in 1|2) ui_jobs= ;; *) return 64 ;; esac
                shift ;;
            -parallel-testing-enabled)
                [ -n "$ui_serial" ] && [ "${2:-}" = NO ] || return 64
                ui_serial=
                shift ;;
            -destination*|-parallel-testing-*|-maximum-concurrent-test-*|-jobs*) return 64 ;;
            -collect-test-diagnostics|-resultBundlePath)
                case "${2:-}" in ''|-*) return 64 ;; esac
                shift ;;
            -only-testing:pocketshellUITests/SmokeUITests/testAddHostAndRunExecSnippet) ;;
            -only-testing:*)
                name=${1#-only-testing:}
                case "$name" in ''|*[!A-Za-z0-9_/]*) return 64 ;; esac
                if cut -d' ' -f1 "$REPO/Scripts/uitest-simulator-only" | grep -Fxq -- "$name"; then
                    listed=1
                else
                    other=1
                fi ;;
            -quiet|-verbose) ;;
            *) other=1 ;;
        esac
        shift
    done
    [ "$listed" = 1 ] && [ "$other" = 0 ] || require_simulator_fallback
}

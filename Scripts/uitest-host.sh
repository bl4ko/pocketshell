#!/bin/sh

reserve_test_host() {
    host_runner=$(command -v olympus-ios-test || printf '%s\n' /usr/local/bin/olympus-ios-test)
    if [ ! -x "$host_runner" ]; then
        [ -z "${OLYMPUS_HOST_FD:-}" ] || return 75
        return 0
    fi
    host_entry=$(IOS_TEST_PIPELINE=pocketshell "$host_runner" --entry) || return 75
    case "$host_entry" in
        disabled) return 0 ;;
        held)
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

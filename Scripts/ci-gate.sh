#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

build=${PS_BUILD_DIR:-$PWD/.build/ci-gate}
cache=${PS_LIBGHOSTTY_CACHE:-$build/libghostty}
max_load=${PS_GATE_MAX_LOAD:-20}
min_free=${PS_GATE_MIN_FREE:-10}
max_wait=${PS_GATE_MAX_WAIT:-1800}
skip=${PS_GATE_TEST_SKIP:-}
deadline=${PS_GATE_DEADLINE:-5100}
lock=$build/ci-gate.pgid
log=$build/step.log
group=$(ps -o pgid= -p $$ | tr -d ' ')
started=$(date +%s)

summary() {
    awk -v root="$PWD/" -v max=6 '
        { gsub("\033\\[[0-9;]*m", "") }
        /^error: (Build failed|fatalError|SwiftCompile |emit-module )/ { next }
        /^✘ Test .* recorded an issue/ || /: error: / || /^error: / || /Fatal error/ {
            while ((i = index($0, root)) > 0) $0 = substr($0, 1, i - 1) substr($0, i + length(root))
            sub(/^✘ Test /, "✘ ")
            sub(/ recorded an issue at /, " at ")
            sub(/ recorded an issue /, " ")
            if (seen[$0]++) next
            if (++n <= max) print
        }
        END { if (n > max) print "... " n - max " more failure lines in the step log" }
    ' "$1" | LC_ALL=en_US.UTF-8 cut -c1-160
}

[ "${1:-}" != summary ] || {
    summary "$2"
    exit 0
}

if [ "${1:-}" != stop ]; then
    . Scripts/uitest-host.sh
    reserve_test_host --supervise "$PWD/Scripts/ci-gate.sh" "$@"
fi

gate_group() {
    case $(ps -o command= -p "$1" 2>/dev/null) in
        *ci-gate.sh*) return 0 ;;
        "") pgrep -g "$1" >/dev/null 2>&1 ;;
        *) return 1 ;;
    esac
}

take_over() {
    old=$(cat "$lock" 2>/dev/null) || return 0
    [ -n "$old" ] && [ "$old" != "$group" ] && gate_group "$old" || return 0
    echo "gate: stopping the earlier run (process group $old)"
    kill -TERM -"$old" 2>/dev/null || true
    n=0
    while pgrep -g "$old" >/dev/null 2>&1 && [ "$n" -lt 10 ]; do
        sleep 1
        n=$((n + 1))
    done
    kill -KILL -"$old" 2>/dev/null || true
}

orphan_shells() {
    ps -U "$(id -u)" -o pid=,ppid=,command= | awk '$2 == 1 && $3 == "-zsh" && NF == 3 {print $1}'
}

hang_up_orphan_shells() {
    shells=$(orphan_shells)
    [ -n "$shells" ] || return 0
    echo "gate: hanging up orphan login shells:" $shells
    kill -HUP $shells 2>/dev/null || true
    sleep 2
    shells=$(orphan_shells)
    [ -z "$shells" ] || kill -KILL $shells 2>/dev/null || true
}

release() {
    [ "$(cat "$lock" 2>/dev/null)" != "$group" ] || rm -f "$lock"
    kill "${watchdog:-}" 2>/dev/null || true
}

mkdir -p "$build"
take_over
[ "${PS_GATE_REAP_SHELLS:-0}" != 1 ] || hang_up_orphan_shells
[ "${1:-}" != stop ] || exit 0
echo "$group" > "$lock"
trap release EXIT
trap 'echo "error: gate stopped by a newer run or its deadline" >&2; exit 143' TERM
(
    end=$((started + deadline))
    while [ "$(date +%s)" -lt "$end" ]; do sleep 10; done
    kill -TERM -"$group"
) </dev/null >/dev/null 2>&1 &
watchdog=$!

fail() {
    [ ! -s "$log" ] || summary "$log" >&2
    echo "error: $*" >&2
    exit 1
}

run() {
    : > "$log"
    { "$@" 2>&1; echo $? > "$log.rc"; } | tee -a "$log" \
        | grep --line-buffered -v -E "^(◇|✔|➜) |^Test (Case|Suite) '.*' (started|passed)|^↳ (Testing Library Version|Target Platform): " || true
    return "$(cat "$log.rc")"
}

lint() {
    find . \( -name .build -o -name DerivedData -o -name .swiftpm -o -name node_modules -o -name '*.xcodeproj' \) -prune \
        -o -name '*.swift' -print0 | xargs -0 swift format lint --strict --parallel
}

unavailable() {
    echo "error: $*" >&2
    exit 75
}

step() {
    echo "== $* (+$(($(date +%s) - started))s)"
}

calm() {
    while :; do
        load=$(sysctl -n vm.loadavg | awk '{print int($2)}')
        free=$(memory_pressure | awk -F': ' '/free percentage/ {sub("%", "", $2); print int($2)}')
        [ -n "$load" ] && [ -n "$free" ] || unavailable "host load gate cannot read load or memory"
        [ "$load" -le "$max_load" ] && [ "$free" -ge "$min_free" ] && return 0
        [ $(($(date +%s) - started)) -lt "$max_wait" ] || unavailable "host busy (load $load, free $free %)"
        echo "wait: host busy (load $load, free $free %)"
        sleep 30
    done
}

for tool in swift zig xcodegen xcodebuild; do
    command -v "$tool" >/dev/null || unavailable "$tool not found"
done

step "gate self-test"
run Scripts/ci-gate-test.sh || fail "Scripts/ci-gate-test.sh"

step "uitest wait test"
run Scripts/uitest-test.sh || fail "Scripts/uitest-test.sh"

step "ship script test"
run python3 -I Scripts/asc-compliance-test.py || fail "Scripts/asc-compliance-test.py"

step "comment check"
run python3 -I Scripts/comment-check.py || fail "Scripts/comment-check.py"

if command -v node >/dev/null 2>&1; then
    step "relay worker test"
    run node --test Relay/worker.test.js || fail "node --test Relay/worker.test.js"
fi

step "swift format lint"
run lint || fail "swift format lint --strict"

calm
step "libghostty"
key=$(cat Scripts/build-libghostty.sh Scripts/libghostty-*.patch | shasum -a 256 | cut -c1-16)-$(zig version)
framework=Packages/Core/Frameworks/GhosttyVt.xcframework
if [ ! -d "$cache/$key/GhosttyVt.xcframework" ]; then
    run env PS_LIBGHOSTTY_BUILD="$cache/work" ZIG_GLOBAL_CACHE_DIR="$cache/zig" Scripts/build-libghostty.sh \
        || fail "libghostty build"
    rm -rf "$cache/$key.tmp"
    mkdir -p "$cache/$key.tmp"
    cp -Rp "$framework" "$cache/$key.tmp/"
    mv "$cache/$key.tmp" "$cache/$key"
fi
if [ "$(cat "$framework/GATE_KEY" 2>/dev/null)" != "$key" ]; then
    rm -rf "$framework"
    mkdir -p "$(dirname "$framework")"
    cp -Rp "$cache/$key/GhosttyVt.xcframework" "$framework"
    echo "$key" > "$framework/GATE_KEY"
fi

calm
step "swift test"
run swift test ${host_jobs:+--jobs "$host_jobs"} --package-path Packages/Core --scratch-path "$build/core" ${skip:+--skip "$skip"} \
    || fail "swift test --package-path Packages/Core"

calm
step "xcodegen"
run xcodegen generate --quiet || fail "xcodegen generate"
for destination in "generic/platform=iOS Simulator" "generic/platform=macOS,variant=Mac Catalyst"; do
    calm
    step "xcodebuild build $destination"
    run xcodebuild build ${host_jobs:+-jobs "$host_jobs"} -project pocketshell.xcodeproj -scheme pocketshell -destination "$destination" \
        -derivedDataPath "$build/dd" -quiet CODE_SIGNING_ALLOWED=NO || fail "xcodebuild build $destination"
done

step "ci gate passed"

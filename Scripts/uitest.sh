#!/bin/sh
# uitest.sh [xcodebuild arguments]   the UI tests on the simulator
# uitest.sh --phone COMMAND...       the same test servers for a reserved USB phone (IOS_UDID), then COMMAND
set -eu

PHONE=
if [ "${1:-}" = --phone ]; then
    shift
    PHONE=${IOS_UDID:?no reserved phone}
fi
REPO=$(cd "$(dirname "$0")/.." && pwd)
SIM=${PS_TEST_SIM:-iPhone 17}
. "$REPO/Scripts/uitest-host.sh"
if [ -z "$PHONE" ]; then
    reserve_test_host --simulator "$SIM" "$REPO/Scripts/uitest.sh" "$@"
    check_ui_selection "$@" || {
        rc=$?
        if [ "$rc" = 64 ]; then
            echo "Invalid simulator options. Keep the reserved destination, 1 or 2 jobs and serial tests." >&2
        fi
        exit "$rc"
    }
fi
DIR=$(mktemp -d)
. "$REPO/Scripts/uitest-wait.sh"
if [ -n "${PS_TEST_PORT_RANGE:-}" ]; then
    PORT=${PS_TEST_PORT:-$(pick_port)}
    BRAIN_PORT=${PS_TEST_BRAIN_PORT:-$(pick_port "$PORT")}
    FILES_PORT=$(pick_port "$PORT" "$BRAIN_PORT")
    TUNNEL_PORT=$(pick_port "$PORT" "$BRAIN_PORT" "$FILES_PORT")
else
    PORT=${PS_TEST_PORT:-24222}
    BRAIN_PORT=${PS_TEST_BRAIN_PORT:-24223}
    FILES_PORT=24224
    TUNNEL_PORT=24225
fi
TMUX_SESSION="psh-uitest-$$"
STATUS_STABLE="$TMUX_SESSION-stable"
STATUS_CHURN="$TMUX_SESSION-churn"
STATUS_GAP="$TMUX_SESSION-gap"
FLICKER_SESSION="$TMUX_SESSION-flicker"
KBSLIDE_SESSION="$TMUX_SESSION-kbslide"
HERDR_SELECT=""
unset HERDR_ENV HERDR_SOCKET_PATH HERDR_PANE_ID HERDR_TAB_ID HERDR_WORKSPACE_ID TMUX
export TMUX_TMPDIR="$DIR/tmux"
mkdir -p "$TMUX_TMPDIR"
VOICE_LOGS="$DIR/voice-logs"
mkdir -p "$VOICE_LOGS"
HERDR_STATE="$DIR/state"
mkdir -p "$HERDR_STATE/herdr/client"
herdr_select() { herdr --session "psh-uitest-sel-$$" "$@"; }
cleanup() {
    if command -v herdr >/dev/null; then
        for s in $HERDR_SELECT psh-uitest-default psh-uitest-kbd; do
            herdr session stop "$s" >/dev/null 2>&1 || true
            herdr session delete "$s" >/dev/null 2>&1 || true
        done
    fi
    kill "${WATCHDOG_PID:-}" 2>/dev/null || true
    kill "${TUNNEL_PID:-}" 2>/dev/null || true
    kill "${FILES_PID:-}" 2>/dev/null || true
    kill "${BRAIN_PID:-}" 2>/dev/null || true
    pkill -f "mock-brain.py $BRAIN_PORT" 2>/dev/null || true
    kill "${SSHD_PID:-}" 2>/dev/null || true
    sock="$TMUX_TMPDIR/tmux-$(id -u)/default"
    server=$(tmux -S "$sock" display-message -p '#{pid}' 2>/dev/null || true)
    kids=$([ -n "$server" ] && pgrep -P "$server" || true)
    tmux -S "$sock" kill-server 2>/dev/null || true
    if [ -n "$kids" ]; then
        sleep 1
        for p in $kids; do kill -HUP "$p" 2>/dev/null || true; done
        sleep 1
        for p in $kids; do kill -KILL "$p" 2>/dev/null || true; done
    fi
    rm -rf "$DIR"
}
trap cleanup EXIT

swift "$REPO/Scripts/gen-test-key.swift" > "$DIR/key.txt"
RAW=$(sed -n 1p "$DIR/key.txt")
PUB=$(sed -n 2p "$DIR/key.txt")

ssh-keygen -t ed25519 -N "" -f "$DIR/host_ed25519" -q
printf '%s\n' "$PUB" > "$DIR/authorized_keys"
chmod 600 "$DIR/authorized_keys"

cat > "$DIR/sshd_config" << EOF
Port $PORT
ListenAddress 127.0.0.1
HostKey "$DIR/host_ed25519"
PidFile "$DIR/sshd.pid"
AuthorizedKeysFile "$DIR/authorized_keys"
StrictModes no
UsePAM no
PasswordAuthentication no
KbdInteractiveAuthentication no
LogLevel QUIET
SetEnv TMUX_TMPDIR=$TMUX_TMPDIR PSH_HERDR_ONLY=psh-uitest PSH_VOICE_LOGS=$VOICE_LOGS XDG_STATE_HOME=$HERDR_STATE
EOF

/usr/sbin/sshd -D -f "$DIR/sshd_config" &
SSHD_PID=$!
SCRIPT_PID=$$
(
    while ps -o stat= -p "$SCRIPT_PID" 2>/dev/null | grep -qv '^Z'; do sleep 1; done
    kill "$SSHD_PID" 2>/dev/null
) >/dev/null 2>&1 &
WATCHDOG_PID=$!
wait_reachable sshd "$PORT" "$SSHD_PID" || exit 1

uv run --no-project --quiet "$REPO/Scripts/mock-brain.py" "$BRAIN_PORT" psh-test-key &
BRAIN_PID=$!
wait_reachable "mock brain" "$BRAIN_PORT" "$BRAIN_PID" 150 || exit 1

PS_TEST_FILES_KEY=$(openssl rand -hex 16)
export PS_TEST_FILES_KEY
/usr/bin/python3 -I "$REPO/Scripts/uitest-files.py" "$FILES_PORT" /tmp "$DIR" &
FILES_PID=$!
wait_reachable "test files" "$FILES_PORT" "$FILES_PID" || exit 1

tmux new-session -d -s "$TMUX_SESSION" -n pshwin
cat > "$DIR/codex.c" << 'EOF'
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc == 1) {
        printf("\033[2J\033[HNew Codex fixture\r\n\r\n› Ask Codex to do anything\r\n\r\n  100%% context left\r\n");
        fflush(stdout);
        for (;;) pause();
    }
    const char *mode = argv[1];
    for (int i = 0;; i++) {
        printf("\033[2J\033[H");
        if (strcmp(mode, "churn") == 0) {
            printf("background update %d\nctx: 14%% used / 86%% left\n", i);
        } else if (strcmp(mode, "gap") == 0 && i % 20 >= 8) {
            printf("agent redraw frame %d\n", i);
        } else {
            printf("finished agent\nctx: 14%% used / 86%% left\n");
        }
        fflush(stdout);
        sleep(1);
    }
}
EOF
cc -O2 -o "$DIR/codex" "$DIR/codex.c"
cat > "$DIR/arrow-prompt.c" << 'EOF'
#include <stdio.h>
#include <sys/ioctl.h>
#include <sys/select.h>
#include <termios.h>
#include <unistd.h>

int main(int argc, char **argv) {
    struct termios original, raw;
    tcgetattr(STDIN_FILENO, &original);
    raw = original;
    cfmakeraw(&raw);
    tcsetattr(STDIN_FILENO, TCSANOW, &raw);
    printf("\033[?1049h");
    int pinned = 0;
    for (;;) {
        struct winsize size;
        ioctl(STDOUT_FILENO, TIOCGWINSZ, &size);
        if (argc > 1 && !pinned) pinned = size.ws_row - 3;
        int rows = pinned ? pinned : size.ws_row;
        printf("\033[2J\033[HSelect an option\033[%d;1HEnter to select\033[%d;1H↑/↓ to navigate · Esc to cancel",
               rows - 2, rows - 1);
        fflush(stdout);
        fd_set input;
        FD_ZERO(&input);
        FD_SET(STDIN_FILENO, &input);
        struct timeval timeout = {0, 100000};
        if (select(STDIN_FILENO + 1, &input, NULL, NULL, &timeout) > 0) {
            char bytes[64];
            ssize_t count = read(STDIN_FILENO, bytes, sizeof(bytes));
            if (count <= 0) break;
            int done = 0;
            for (ssize_t i = 0; i < count; i++) {
                if (bytes[i] == '\r' || bytes[i] == '\n' || bytes[i] == 3) done = 1;
            }
            if (done) break;
        }
    }
    printf("\033[?1049l");
    fflush(stdout);
    tcsetattr(STDIN_FILENO, TCSANOW, &original);
    return 0;
}
EOF
cc -O2 -o "$DIR/arrow-prompt" "$DIR/arrow-prompt.c"
mkdir "$DIR/fakeagent"
cat > "$DIR/fakeagent/claude.c" << 'EOF'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

int main(int argc, char **argv) {
    const char *log = getenv("PSH_FAKE_CLAUDE_LOG");
    FILE *file = log ? fopen(log, "a") : NULL;
    if (file) {
        char cwd[1024];
        fprintf(file, "%s", getcwd(cwd, sizeof cwd) ? cwd : "?");
        for (int i = 1; i < argc; i++) fprintf(file, " %s", argv[i]);
        fprintf(file, "\n");
        fclose(file);
    }
    struct termios original, raw;
    tcgetattr(STDIN_FILENO, &original);
    raw = original;
    cfmakeraw(&raw);
    tcsetattr(STDIN_FILENO, TCSANOW, &raw);
    int ask = argc > 1 && strcmp(argv[1], "--psh-ask") == 0;
    if (ask) {
        printf("\033[2J\033[H"
            "─────────────────────────────────────────────────────────────\r\n"
            " ☐ UniFi site\r\n\r\n"
            "│ UniFi auto-update is one site-wide setting: it covers switches\r\n"
            "│ and the AP. Turn it off site-wide for psh-uitest?\r\n\r\n"
            "❯ 1. Off site-wide (Recommended)\r\n"
            "     Devices update only in the monthly window.\r\n"
            "  2. Keep on\r\n"
            "     Only the alerts.\r\n"
            "  3. Type something.\r\n"
            "─────────────────────────────────────────────────────────────\r\n"
            "  4. Chat about this\r\n\r\n"
            "Enter to select · ↑/↓ to navigate · Esc to cancel\r\n");
    } else {
        printf("\033[2J\033[H> \r\n\r\n  ? for shortcuts\r\n  auto mode on (shift+tab to cycle)\r\n");
    }
    fflush(stdout);
    time_t armed = 0;
    char byte;
    while (read(STDIN_FILENO, &byte, 1) == 1) {
        if (ask && byte >= '1' && byte <= '9') {
            ask = 0;
            FILE *answers = log ? fopen(log, "a") : NULL;
            if (answers) {
                fprintf(answers, "answer %c\n", byte);
                fclose(answers);
            }
            printf("\033[2J\033[H⏺ Answered %c.\r\n\r\n> \r\n\r\n  ? for shortcuts\r\n", byte);
            fflush(stdout);
            continue;
        }
        if (byte != 3) continue;
        if (armed && time(NULL) - armed <= 2) break;
        armed = time(NULL);
    }
    tcsetattr(STDIN_FILENO, TCSANOW, &original);
    printf("\033[2J\033[H");
    return 0;
}
EOF
cc -O2 -o "$DIR/fakeagent/claude" "$DIR/fakeagent/claude.c"
tmux new-session -d -s "$STATUS_STABLE" -n stable "$DIR/codex stable"
tmux new-session -d -s "$STATUS_CHURN" -n churn "$DIR/codex churn"
tmux new-session -d -s "$STATUS_GAP" -n gap "$DIR/codex gap"
tmux set-option -t "$STATUS_STABLE" automatic-rename off
tmux set-option -t "$STATUS_CHURN" automatic-rename off
tmux set-option -t "$STATUS_GAP" automatic-rename off

cat > "$DIR/repaint.c" << 'EOF'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <termios.h>
#include <unistd.h>

int main(int argc, char **argv) {
    int frame = argc > 1 ? atoi(argv[1]) : 0;
    struct termios tty;
    tcgetattr(STDIN_FILENO, &tty);
    tty.c_lflag &= ~(ECHO | ECHONL);
    tcsetattr(STDIN_FILENO, TCSANOW, &tty);
    for (;;) {
        struct winsize size;
        ioctl(STDOUT_FILENO, TIOCGWINSZ, &size);
        int rows_per_chunk = (size.ws_row + 1) / 2;
        size_t capacity = (size.ws_col + 24) * rows_per_chunk;
        char *output = malloc(capacity);
        write(STDOUT_FILENO, "\033[?25l", 6);
        for (int first = 1; first <= size.ws_row; first += rows_per_chunk) {
            size_t offset = 0;
            int last = first + rows_per_chunk - 1;
            if (last > size.ws_row) last = size.ws_row;
            if (first == 1) {
                offset += snprintf(output + offset, capacity - offset, "\033[1;1H");
            }
            for (int row = first; row <= last; row++) {
                offset += snprintf(output + offset, capacity - offset, "\033[48;2;%d;%d;0m", frame % 2 ? 8 : 0, frame % 2 ? 0 : 8);
                memset(output + offset, ' ', size.ws_col);
                offset += size.ws_col;
                if (row < size.ws_row) {
                    memcpy(output + offset, "\r\n", 2);
                    offset += 2;
                }
            }
            write(STDOUT_FILENO, output, offset);
            usleep(100000);
        }
        write(STDOUT_FILENO, "\033[?25h\033[1;1H", 12);
        free(output);
        frame++;
        usleep(100000);
    }
}
EOF
cc -O2 -o "$DIR/repaint" "$DIR/repaint.c"
tmux new-session -d -s "$FLICKER_SESSION" -n flicker "$DIR/repaint 0"
tmux split-window -h -t "$FLICKER_SESSION":0 "$DIR/repaint 1"
tmux split-window -v -t "$FLICKER_SESSION":0.0 "$DIR/repaint 0"
tmux split-window -v -t "$FLICKER_SESSION":0.2 "$DIR/repaint 1"
tmux select-layout -t "$FLICKER_SESSION":0 tiled
tmux select-pane -t "$FLICKER_SESSION":0.0
tmux set-option -t "$FLICKER_SESSION" automatic-rename off
tmux new-session -d -s "$KBSLIDE_SESSION" -n kbslide "env PS1='kb\$ ' /bin/sh"

if command -v herdr >/dev/null; then
    HERDR_SELECT="psh-uitest-sel-$$"
    # Herdr starts agents in the pane's interactive shell. Only the fixture may answer to "codex".
    HERDR_BIN=$(command -v herdr)
    cat > "$DIR/herdr.toml" << 'EOF'
onboarding = false
[terminal]
default_shell = "/bin/sh"
shell_mode = "non_login"
EOF
    HERDR_CONFIG_PATH="$DIR/herdr.toml" PATH="$DIR:/usr/bin:/bin" \
        "$HERDR_BIN" --session "$HERDR_SELECT" server >/dev/null 2>&1 &
    for _ in $(seq 1 50); do
        herdr_select status server --json 2>/dev/null | grep -q '"running":true' && break
        sleep 0.2
    done
    herdr_select workspace create --label sel >/dev/null
    herdr_select pane run w1:p1 "command -v codex > '$DIR/agent-path'" >/dev/null
    for _ in $(seq 1 50); do
        [ -s "$DIR/agent-path" ] && break
        sleep 0.1
    done
    [ "$(cat "$DIR/agent-path")" = "$DIR/codex" ] || { echo "Unexpected Codex executable" >&2; exit 1; }
    herdr_select pane split w1:p1 --direction right --no-focus >/dev/null
    herdr_select tab create --label second --no-focus >/dev/null
    herdr_select tab create --label agent --no-focus >/dev/null
    herdr_select pane report-agent --source psh-uitest --agent claude --state idle w1:p4 >/dev/null
    herdr_select pane run w1:p1 'clear; for i in $(seq 1 40); do echo LEFTPANE$i; done' >/dev/null
    herdr_select pane run w1:p2 'clear; for i in $(seq 1 40); do echo RIGHTPANE$i; done' >/dev/null
    herdr_select pane run w1:p3 'clear; for i in $(seq 1 400); do echo VIEWROW$i; done' >/dev/null
    cat > "$DIR/far-machine" << EOF
#!/bin/sh
# What Herdr writes when its client switches to a saved machine.
id=00000000000000000000000000000fab
printf '{"version":1,"ssh":[{"id":"%s","label":"psh-uitest-far","target":"psh-uitest.invalid","session":"default","enabled":true}]}' \
    \$id > "$HERDR_STATE/herdr/client/endpoints.json"
for client in "$HERDR_STATE"/pocketshell/herdr/*/herdr/client; do
    printf '{"version":1,"selected_profile":"%s"}' \$id > "\$client/endpoint-selection.json"
done
EOF
fi

export TEST_RUNNER_PS_TEST_KEY="$RAW" \
    TEST_RUNNER_PS_TEST_PORT="$PORT" \
    TEST_RUNNER_PS_TEST_USER="$(whoami)" \
    TEST_RUNNER_PS_TEST_TMUX="$TMUX_SESSION" \
    TEST_RUNNER_PS_TEST_STATUS_STABLE="$STATUS_STABLE" \
    TEST_RUNNER_PS_TEST_STATUS_CHURN="$STATUS_CHURN" \
    TEST_RUNNER_PS_TEST_STATUS_GAP="$STATUS_GAP" \
    TEST_RUNNER_PS_TEST_FLICKER="$FLICKER_SESSION" \
    TEST_RUNNER_PS_TEST_KBSLIDE="$KBSLIDE_SESSION" \
    TEST_RUNNER_PS_TEST_ARROW_PROMPT="$DIR/arrow-prompt" \
    TEST_RUNNER_PS_TEST_HERDR_SELECT="$HERDR_SELECT" \
    TEST_RUNNER_PS_TEST_HERDR_FAR="$DIR/far-machine" \
    TEST_RUNNER_PS_TEST_FAKE_AGENT="$DIR/fakeagent" \
    TEST_RUNNER_PS_TEST_BRAIN_URL="http://127.0.0.1:$BRAIN_PORT/v1" \
    TEST_RUNNER_PS_TEST_BRAIN_KEY="psh-test-key" \
    TEST_RUNNER_PS_TEST_FILES_URL="http://127.0.0.1:$FILES_PORT" \
    TEST_RUNNER_PS_TEST_FILES_KEY="$PS_TEST_FILES_KEY" \
    TEST_RUNNER_PS_TEST_VOICE_LOGS="$VOICE_LOGS"

if [ -n "$PHONE" ]; then
    export TEST_RUNNER_PS_TEST_TUNNEL="$TUNNEL_PORT,$PORT,$BRAIN_PORT,$FILES_PORT"
    /usr/bin/python3 -I "$REPO/Scripts/uitest-tunnel.py" "$PHONE" "$TUNNEL_PORT" "$PORT" "$BRAIN_PORT" "$FILES_PORT" &
    TUNNEL_PID=$!
    "$@"
    exit
fi

cd "$REPO"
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
xcrun simctl spawn "$UDID" defaults write -g AppleKeyboards -array \
    "en_US@sw=QWERTY;hw=Automatic" "ja_JP-Romaji@sw=Japanese-Romaji;hw=Automatic" \
    "ko_KR@sw=Korean 2-set;hw=Automatic" 2>/dev/null || true
xcrun simctl spawn "$UDID" defaults write com.apple.keyboard.preferences AutomaticMinimizationEnabled -bool false \
    2>/dev/null || true
xcrun simctl spawn "$UDID" launchctl stop com.apple.SpringBoard 2>/dev/null || true
xcrun simctl uninstall "$UDID" com.bl4ko.pocketshell 2>/dev/null || true
if [ "$#" -eq 0 ]; then
    set -- "-only-testing:pocketshellUITests"
fi
xcodebuild test ${ui_jobs:+-jobs "$ui_jobs"} ${ui_serial:+-parallel-testing-enabled "$ui_serial"} \
  -scheme pocketshell \
  -derivedDataPath "${PS_TEST_DERIVED:-$HOME/Library/Developer/Xcode/DerivedData/pocketshell-uitest}" \
  -destination "$DEST" \
  "$@"

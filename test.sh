#!/bin/bash
# Tests the service logic without root and without touching the real LED or service:
# builds magsafe-led.c with simulated LED access, its own paths and notification names.
# The window group tests the app itself in the same way; its window shows up for a few seconds.
# The groups run at the same time, each with its own service. Takes about 30 seconds.
# One group: ./test.sh color|melody|dark|sessions|system|app|cli|window
set -euo pipefail
cd "$(dirname "$0")"
if [ $# -eq 0 ]; then
    PIDS=
    for group in color melody dark sessions system app cli window; do ./test.sh $group & PIDS="$PIDS $!"; done
    FAILED=0
    for pid in $PIDS; do wait "$pid" || FAILED=1; done
    exit $FAILED
fi
GROUP=$1
T=$(mktemp -d "${TMPDIR:-/tmp}/magsafe-led-test.XXXXXX")
mkdir "$T/run"
printf '0 2\n' > "$T/state" # format of earlier versions, means "color"

if [ "$GROUP" = window ]; then
    # Own bundle id, settings, state file and notification names.
    ID=local.magsafe-led.window-test
    python3 - "$T" <<'PY'
import sys
t = sys.argv[1]
s = open('app/MagsafeLED.swift').read()
def swap(a, b):
    global s
    assert a in s, a
    s = s.replace(a, b)
swap('"local.magsafe-led.', '"test-window.magsafe-led.')
swap('"/Library/Application Support/MagsafeLED/state"', f'"{t}/state"')
swap('"/var/run/magsafe-led"', f'"{t}/run"')
swap('NSHomeDirectory() + "/.claude/settings.json"', f'"{t}/claude/settings.json"')
swap('        applyPlacement(inMenuBar: model.hidesInMenuBar)\n',
     '        applyPlacement(inMenuBar: model.hidesInMenuBar)\n        if CommandLine.arguments.count > 1 { runWindowTest() }\n')
open(t + '/test.swift', 'w').write(s + open('app/window-test.swift').read())
PY
    BIN="Test.app/Contents/MacOS/MagsafeLED"
    mkdir -p "$T/one/Test.app/Contents/MacOS" "$T/two"
    sed "s/local.magsafe-led.app/$ID/" app/Info.plist > "$T/one/Test.app/Contents/Info.plist"
    swiftc -parse-as-library -import-objc-header app/Bridging.h -target arm64-apple-macos14.0 "$T/test.swift" app/ClaudeHooks.swift -o "$T/one/$BIN"
    cp -R "$T/one/Test.app" "$T/two/"
    defaults delete $ID >/dev/null 2>&1 || true
    CODE=0
    "$T/one/$BIN" "$T/two/$BIN" > "$T/log" 2> "$T/errors" || CODE=$?
    state() { if [ "$(cat "$T/state")" = "$2" ]; then echo "ok    $1" >> "$T/log"; else echo "FAIL  $1: state '$(cat "$T/state")', expected '$2'" >> "$T/log"; fi; }
    state "window: closing it keeps the LED control on" cm
    defaults write $ID hideInMenuBar -bool true
    echo cmq > "$T/state"
    "$T/one/$BIN" start-in-menu-bar >> "$T/log" 2>> "$T/errors" || CODE=$?
    state "quit turns the LED control off" cmq
    "$T/one/$BIN" logout >> "$T/log" 2>> "$T/errors" || CODE=$?
    state "logout keeps the LED control on" cm
    cat "$T/log"
    defaults delete $ID >/dev/null 2>&1 || true
    # All 27 checks have to be there: a crash in the middle is a failure too.
    [ $CODE -eq 0 ] && [ "$(grep -c '^ok' "$T/log")" -eq 27 ] && ! grep -q '^FAIL' "$T/log" || { cat "$T/errors"; echo "FAIL  window group (exit code $CODE)"; exit 1; }
    echo "ok    window: closing it quits the app"
    exit 0
fi

python3 - "$T" "$GROUP" <<'PY'
import re, sys
t, group = sys.argv[1:]
s = open('magsafe-led.c').read()
def swap(a, b):
    global s
    assert a in s, a
    s = s.replace(a, b)
swap('"local.magsafe-led.', f'"test-{group}.magsafe-led.')
swap('geteuid() != 0', '0')
swap('"/var/run/magsafe-led"', f'"{t}/run"')
swap('"/Library/Application Support/MagsafeLED/state"', f'"{t}/state"')
# Claude is usually open while this runs, so look for a stand-in instead.
swap('"/claude/versions/"', f'"/fake-cli-{group}/versions/"')
swap('+ 1, "claude")', f'+ 1, "test-fake-{group}")')
swap('+ 1, "Claude")', f'+ 1, "Test-Fake-{group}")')
def stub(pattern, code):
    global s
    s, n = re.subn(pattern + r' \{.*?\n\}', lambda _: code, s, flags=re.S)
    assert n == 1, pattern
swap('"com.apple.system.powersources', f'"test-{group}.power')
# Signals stand in for sleep, wake and macOS changing the LED.
swap('    watch_signal(SIGINT);\n', '''    watch_signal(SIGINT);
    void (^on)(int, dispatch_block_t) = ^(int sig, dispatch_block_t block) {
        signal(sig, SIG_IGN);
        dispatch_source_t s = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, sig, 0, q);
        dispatch_source_set_event_handler(s, block);
        dispatch_resume(s);
    };
    on(SIGUSR1, ^{ on_power(NULL, 0, kIOMessageSystemWillSleep, NULL); });
    on(SIGUSR2, ^{ on_power(NULL, 0, kIOMessageSystemHasPoweredOn, NULL); });
    on(SIGHUP, ^{ fake = LED_SYSTEM; });
''')
stub(r'static int led_read\(void\)', 'static int fake; static int led_read(void) { return fake; }')
stub(r'static bool led_write\(uint8_t value\)', 'static bool led_write(uint8_t value) { fake = value; fprintf(stderr, "%d\\n", value); return true; }')
open(t + '/test.c', 'w').write(s)
PY
clang -Wall -Wextra "$T/test.c" -framework IOKit -framework CoreFoundation -o "$T/led"

: > "$T/log"
"$T/led" daemon 2>> "$T/log" &
DAEMON=$!
trap 'kill $DAEMON 2>/dev/null || true' EXIT
sleep 0.5

FAILED=0
# check <name> <expected LED values, repeats collapsed> <seconds to wait> <command...>
check() {
    local name=$1 expected=$2 wait=$3 before got
    shift 3
    before=$(wc -l < "$T/log")
    "$@"
    sleep "$wait"
    got=$(tail -n +$((before + 1)) "$T/log" | uniq | tr '\n' ' ' | sed 's/ $//')
    if [ "$got" = "$expected" ]; then echo "ok    $name"; else echo "FAIL  $name: expected '$expected', got '$got'"; FAILED=1; fi
}
hook() { printf '{"session_id":"%s"}' "$2" | sh -c "'$T/led' claude-$1 || true"; }
# The LED values of the melody in magsafe-led.c, repeats collapsed.
melody() { sed -n 's/^    "\([GO.]*\)".*/\1/p' magsafe-led.c | fold -w 1 | tr 'GO.' '341' | uniq | tr '\n' ' ' | sed 's/ $//'; }
finish_and_reply() { hook stop "$1"; sleep "$2"; hook start "$1"; }
finish_and_tool_call() { hook stop "$1"; sleep 0.1; hook start "$2"; }
# is <name> <value> <expected value>
is() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: expected '$3', got '$2'"; FAILED=1; fi; }
code() { local c=0; "$@" >/dev/null 2>&1 || c=$?; echo $c; }

# fake_claude <path> <app|terminal|background|orphan> [seconds]: a stand-in for Claude, quits after 5 s.
# background: a process without a terminal and its child with a virtual one.
# orphan: has a virtual terminal, but the process that started it is gone.
fake_claude() {
    local seconds=${3:-5}
    mkdir -p "$(dirname "$1")"
    [ -e "$1" ] || clang -x c - -o "$1" <<'C'
#include <stdlib.h>
#include <unistd.h>
#include <util.h>
int main(int argc, char **argv) {
    int fd;
    if (argc > 2) {
        setsid();
        if (forkpty(&fd, NULL, NULL, NULL) < 0) return 1;
    }
    sleep((unsigned)atoi(argv[1]));
}
C
    case $2 in
    app) "$1" "$seconds" & ;;
    terminal) script -q /dev/null "$1" "$seconds" </dev/null >/dev/null & ;;
    background) "$1" "$seconds" background & ;;
    orphan) script -q /dev/null sh -c "('$1' $seconds &); sleep $seconds" </dev/null >/dev/null & ;;
    esac
}
# The user quits Claude in the terminal, its background processes stay.
quit_terminal_only() { fake_claude "$1" background 14; fake_claude "$1" terminal; }
# The "o" option: off while Claude is not open. The service notices within 4 s.
set_option() { printf 'co\n' > "$T/state"; "$T/led" style color; }

# 1 = off, 3 = green, 4 = orange
case $GROUP in
color)
    check "color: A starts"                    "4" 0.4 hook start A
    check "color: B starts"                    "4" 0.4 hook start B
    check "color: A stops, B still works"      "4" 0.4 hook stop A
    check "color: B is interrupted"            "3" 0.4 hook end B
    sleep 1 & DEAD=$!
    wait $DEAD
    check "color: crashed session is dropped"  ""  3.5 sh -c "echo $DEAD > '$T/run/C'"
    [ ! -e "$T/run/C" ] || { echo "FAIL  crashed session file is still there"; FAILED=1; }
    check "color: D starts"                    "4" 0.4 hook start D
    check "color: D stops, option off"         "3" 0.4 hook stop D
    ;;
melody)
    printf 'cm\n' > "$T/state"
    check "melody option: A and B start"       "4" 0.4 sh -c "echo 0 > '$T/run/A'; echo 0 > '$T/run/B'; '$T/led' style color"
    check "melody option: A stops, B works"    "4" 0.4 hook stop A
    # A pause after orange, four flashes, then green stays on.
    check "melody option: B stops"             "1 3 1 4 1 3 1 4 1 3" 2.6 hook stop B
    check "melody option: C starts"            "4" 0.4 hook start C
    check "melody option: C is interrupted"    "3" 0.4 hook end C
    hook start C
    sleep 0.3
    check "melody option: new prompt stops it" "1 3 4" 0.4 finish_and_reply C 0.35
    printf 'com\n' > "$T/state"
    check "both options: ends dark"            "1 3 1 4 1 3 1 4 1" 2.6 hook stop C
    "$T/led" style dark
    "$T/led" style color
    is "both options: kept by a style switch"  "$(cat "$T/state")" com
    ;;
dark)
    check "switch to dark"                     "1" 0.4 "$T/led" style dark
    check "dark: start"                        "1" 0.4 hook start A
    check "dark: interrupted, no melody"       "1" 0.4 hook end A
    check "dark: stop plays the 10 s melody"  "$(melody)" 10.3 hook stop A
    check "dark: new prompt stops the melody"  "3 1 4 1" 0.4 finish_and_reply A 0.57 # green and orange fit in
    hook stop A
    sleep 0.05 # still in the first green
    check "style switch stops the melody"      "3" 0.4 "$T/led" style color
    ;;
sessions)
    "$T/led" style dark
    hook start A
    hook start B
    sleep 0.3
    # Waits that end between two steps of 230 ms.
    check "dark: tool call of B, A's melody goes on" "3 1 4" 0.45 finish_and_tool_call A B
    check "dark: B stops, melody starts over"  "1 3 1 4" 0.57 hook stop B
    check "same style again stops it"          "1" 0.4 "$T/led" style dark
    check "blink command plays it"             "3 1 4" 0.57 "$T/led" blink
    "$T/led" style dark
    # Session ids. Quotes inside a prompt are escaped in JSON.
    printf '%s' '{"prompt":"\"session_id\":\"fake\"","session_id" : "real-1"}' | "$T/led" claude-start
    is "session id is not taken from a prompt" "$(ls "$T/run")" real-1
    is "session file holds a pid"              "$(grep -cE '^[0-9]+$' "$T/run/real-1")" 1
    hook end real-1
    hook start ../../state
    is "bad session id becomes unknown"        "$(ls "$T/run")" unknown
    echo '{}' | "$T/led" claude-end
    is "missing session id becomes unknown"    "$(ls "$T/run")" ""
    is "exit code: unknown command"            "$(code "$T/led" nonsense)" 2
    is "exit code: unknown style"              "$(code "$T/led" style nonsense)" 1
    is "status shows the style"                "$("$T/led" status | head -1)" "style: dark"
    ;;
system)
    # The LED loses flashes when steps are too short or colors follow each other directly.
    python3 - > "$T/fits" <<'PY'
import re
s = open('magsafe-led.c').read()
step = int(re.search(r'MELODY_STEP_MS (\d+)', s)[1])
notes = [''.join(re.findall(r'"([GO.]+)"', m)) for m in re.findall(r'char MELODY\w*\[\] =(.*?);', s, re.S)]
print(len(notes) == 2 and step > 215 and all(n.endswith('.') and not re.search('GO|OG', n) for n in notes))
PY
    is "melodies fit the speed of the LED"     "$(cat "$T/fits")" True
    CHANGED=test-system.magsafe-led.changed
    check "old state format: dark"             "1" 0.4 sh -c "printf '0 1\n' > '$T/state'; notifyutil -p $CHANGED"
    check "old state format: color"            "3" 0.4 sh -c "printf '0 2\n' > '$T/state'; notifyutil -p $CHANGED"
    check "cable plugged in or out"            "3" 0.4 notifyutil -p test-system.power.source
    check "charging state changed"             "3" 0.4 notifyutil -p test-system.power
    check "macOS changed the LED"              "3" 4.6 kill -HUP $DAEMON
    check "wake"                               "3" 0.4 kill -USR2 $DAEMON
    check "app quit: macOS takes over"         "0" 0.4 sh -c "printf 'comq\n' > '$T/state'; notifyutil -p $CHANGED"
    check "app quit: Claude starts"            ""  0.4 hook start Q
    check "app quit: no melody"                ""  0.6 hook stop Q
    check "app quit: wake"                     ""  3.5 kill -USR2 $DAEMON
    check "app opened again"                   "3" 0.4 sh -c "printf 'c\n' > '$T/state'; notifyutil -p $CHANGED"
    "$T/led" style dark
    hook stop A
    sleep 0.05
    check "sleep stops the melody"             "1" 0.5 kill -USR1 $DAEMON
    check "service stops, macOS takes over"    "0" 0.4 kill -TERM $DAEMON
    ;;
app)
    check "option: Claude is not open"         "1" 0.4 set_option
    check "option: app opens, then quits"      "3 1" 9.5 fake_claude "$T/Test-Fake-app" app
    ;;
cli)
    check "option: session works"              "4" 0.4 sh -c "printf 'co\n' > '$T/state'; echo 0 > '$T/run/A'; '$T/led' style color"
    check "option: session ends"               "1" 0.4 hook end A
    "$T/led" style dark
    "$T/led" style color
    [ "$(cat "$T/state")" = co ] || { echo "FAIL  switching the style lost the option"; FAILED=1; }
    check "option: CLI opens, then quits"      "3 1" 9.5 fake_claude "$T/fake-cli-cli/versions/1.2.3" terminal
    CLI="$T/fake-cli-cli/versions/1.2.3"
    check "option: orphaned CLI is ignored"    ""  5.5 fake_claude "$CLI" orphan
    check "option: CLI quits, background stays" "3 1" 9.5 quit_terminal_only "$CLI"
    is "background CLI was still running"      "$(pgrep -f "$CLI 14 background" | wc -l | tr -d ' ')" 2
    check "option: background session works"   "4" 0.4 sh -c "echo 0 > '$T/run/A'; notifyutil -p test-cli.magsafe-led.changed"
    check "option: background session ends"    "1" 0.4 hook end A
    ;;
*)  echo "groups: color | melody | dark | sessions | system | app | cli | window"; FAILED=1 ;;
esac
exit $FAILED

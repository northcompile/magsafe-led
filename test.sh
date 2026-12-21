#!/bin/bash
# Tests the service logic without root and without touching the real LED or service:
# builds magsafe-led.c with simulated LED access, its own paths and notification names.
# The window group tests the app itself in the same way; its window shows up for a few seconds.
# The groups run at the same time, each with its own service. Takes about 15 seconds.
# One group: ./test.sh color|dark|app|cli|window
set -euo pipefail
cd "$(dirname "$0")"
if [ $# -eq 0 ]; then
    PIDS=
    for group in color dark app cli window; do ./test.sh $group & PIDS="$PIDS $!"; done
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
swap('        applyPlacement(inMenuBar: model.hidesInMenuBar)\n',
     '        applyPlacement(inMenuBar: model.hidesInMenuBar)\n        if CommandLine.arguments.count > 1 { runWindowTest() }\n')
open(t + '/test.swift', 'w').write(s + open('app/window-test.swift').read())
PY
    BIN="Test.app/Contents/MacOS/MagsafeLED"
    mkdir -p "$T/one/Test.app/Contents/MacOS" "$T/two"
    sed "s/local.magsafe-led.app/$ID/" app/Info.plist > "$T/one/Test.app/Contents/Info.plist"
    swiftc -parse-as-library -import-objc-header app/Bridging.h -target arm64-apple-macos14.0 "$T/test.swift" -o "$T/one/$BIN"
    cp -R "$T/one/Test.app" "$T/two/"
    defaults delete $ID >/dev/null 2>&1 || true
    CODE=0
    "$T/one/$BIN" "$T/two/$BIN" > "$T/log" 2> "$T/errors" || CODE=$?
    defaults write $ID hideInMenuBar -bool true
    "$T/one/$BIN" start-in-menu-bar >> "$T/log" 2>> "$T/errors" || CODE=$?
    cat "$T/log"
    defaults delete $ID >/dev/null 2>&1 || true
    # All 8 checks have to be there: a crash in the middle is a failure too.
    [ $CODE -eq 0 ] && [ "$(grep -c '^ok' "$T/log")" -eq 8 ] && ! grep -q '^FAIL' "$T/log" || { cat "$T/errors"; echo "FAIL  window group (exit code $CODE)"; exit 1; }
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
def stub(pattern, code):
    global s
    s, n = re.subn(pattern + r' \{.*?\n\}', lambda _: code, s, flags=re.S)
    assert n == 1, pattern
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
finish_and_reply() { hook stop A; sleep 0.57; hook start A; } # the first green and orange fit in

# A stand-in for Claude that quits after 5 s.
fake_claude() {
    mkdir -p "$(dirname "$1")"
    echo 'int sleep(unsigned); int main(void) { sleep(5); }' | clang -x c - -o "$1"
    "$1" &
}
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
    ;;
dark)
    check "switch to dark"                     "1" 0.4 "$T/led" style dark
    check "dark: start"                        "1" 0.4 hook start A
    check "dark: interrupted, no melody"       "1" 0.4 hook end A
    check "dark: stop plays the 10 s melody"  "$(melody)" 10.3 hook stop A
    check "dark: new prompt stops the melody"  "3 1 4 1" 0.4 finish_and_reply
    hook stop A
    sleep 0.05 # still in the first green
    check "style switch stops the melody"      "3" 0.4 "$T/led" style color
    ;;
app)
    check "option: Claude is not open"         "1" 0.4 set_option
    check "option: app opens, then quits"      "3 1" 9.5 fake_claude "$T/Test-Fake-App"
    ;;
cli)
    check "option: session works"              "4" 0.4 sh -c "printf 'co\n' > '$T/state'; echo 0 > '$T/run/A'; '$T/led' style color"
    check "option: session ends"               "1" 0.4 hook end A
    "$T/led" style dark
    "$T/led" style color
    [ "$(cat "$T/state")" = co ] || { echo "FAIL  switching the style lost the option"; FAILED=1; }
    check "option: CLI opens, then quits"      "3 1" 9.5 fake_claude "$T/fake-cli-cli/versions/1.2.3"
    ;;
*)  echo "groups: color | dark | app | cli | window"; FAILED=1 ;;
esac
exit $FAILED

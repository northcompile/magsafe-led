#!/bin/bash
# Tests the service logic without root and without touching the real LED or service:
# builds magsafe-led.c with simulated LED access, its own paths and notification names.
# The groups run at the same time, each with its own service. Takes about 15 seconds.
# One group: ./test.sh color|dark|app|cli
set -euo pipefail
cd "$(dirname "$0")"
if [ $# -eq 0 ]; then
    PIDS=
    for group in color dark app cli; do ./test.sh $group & PIDS="$PIDS $!"; done
    FAILED=0
    for pid in $PIDS; do wait "$pid" || FAILED=1; done
    exit $FAILED
fi
GROUP=$1
T=$(mktemp -d "${TMPDIR:-/tmp}/magsafe-led-test.XXXXXX")
mkdir "$T/run"
printf '0 2\n' > "$T/state" # format of earlier versions, means "color"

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
blinks() { local s=; for _ in $(seq "$1"); do s="$s 3 1"; done; echo "${s# }"; }
finish_and_reply() { hook stop A; sleep 0.42; hook start A; } # two blinks fit in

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
    check "dark: interrupted, no blinking"     "1" 0.4 hook end A
    check "dark: stop blinks 40 times in 10 s" "$(blinks 40)" 10.3 hook stop A
    check "dark: new prompt stops blinking"    "3 1 3 1" 0.4 finish_and_reply
    hook stop A
    sleep 0.2
    check "style switch stops blinking"        "3" 0.4 "$T/led" style color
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
*)  echo "groups: color | dark | app | cli"; FAILED=1 ;;
esac
exit $FAILED

#!/bin/bash
# Tests for tools/sof-test/stress.sh: which devices it records from, and that a failing check never
# ends in OK. Fake rec, sofctl, sleep and log, so no audio device is used; runs on Linux and macOS.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../tools/sof-test/stress.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; failed=0
ok()  { pass=$((pass + 1)); echo "ok    $1"; }
bad() { failed=$((failed + 1)); echo "FAIL  $1"; sed 's/^/      | /' <<<"${2:-}"; }

mkdir "$T/bin"
printf '#!/bin/bash\nexit 0\n' > "$T/bin/sleep"
# rec <uid> <seconds>: notes the UID, prints a line like the real one with all of the asked time
cat > "$T/rec" <<'FAKE'
#!/bin/bash
echo "$1" >> "$SIM/recorded"
[ "${FAIL_REC:-}" != "$1" ] || { echo "device not found" >&2; exit 1; }
printf '%-36s %.2f s  rms L  -50.0 R  -50.0 dBFS  peak L   100 R   100  zeros 0\n' "$1" "$2"
FAKE
cat > "$T/sofctl" <<'FAKE'
#!/bin/bash
case "$1 ${2:-}" in
"devices ")	[ -s "$SIM/devices" ] || exit 1; cat "$SIM/devices" ;;
"mute get")	echo "dev 82 mute 0" ;;
"nr get")	grep -q '^nr' "$SIM/devices" || exit 1; echo "SofNrStrength was 50" ;;
"mute "*)	[ "${FAIL_SET:-}" != mute ] ;;
"nr "*)		[ "${FAIL_SET:-}" != nr ] ;;
"status ")	printf 'IpcTimeouts        0\nStalls             0\nWatchdogRestarts   0\n' ;;
*)		exit 2 ;;
esac
FAKE
cat > "$T/log" <<'FAKE'
#!/bin/bash
[ -z "${NO_LOG:-}" ] || exit 0
echo "VoodooHDA SOF: DMIC capture started"; echo "VoodooHDA SOF: DMIC capture stopped"
[ -z "${LOG_LINE:-}" ] || echo "$LOG_LINE"
FAKE
chmod +x "$T/bin/sleep" "$T/rec" "$T/sofctl" "$T/log"

# start NAME DEVICES [VAR=value ...]: one run in its own directory, in the background
start() {
	local d="$T/run-$1"; mkdir "$d"
	cp "$SCRIPT" "$T/rec" "$T/sofctl" "$d/"; printf '%b' "$2" > "$d/devices"; : > "$d/recorded"
	shift 2
	( rc=0; env PATH="$T/bin:$PATH" SIM="$d" SOF_STRESS_LOG="$T/log" TMPDIR="$d" "$@" bash "$d/stress.sh" > "$d/out" 2>&1 || rc=$?; echo "$rc" > "$d/rc" ) &
}
# expect NAME TITLE RC GREP [COUNT UID]...
expect() {
	local d="$T/run-$1" title="$2" want="$3" text="$4" n; shift 4
	[ "$(cat "$d/rc")" = "$want" ] || { bad "$title: exit $(cat "$d/rc"), expected $want" "$(tail -15 "$d/out")"; return; }
	grep -qF -- "$text" "$d/out" || { bad "$title: no '$text'" "$(tail -15 "$d/out")"; return; }
	while [ $# -gt 0 ]; do
		n=$(grep -cxF -- "$2" "$d/recorded" || true)
		[ "$n" = "$1" ] || { bad "$title: $n recordings from $2, expected $1" "$(sort "$d/recorded" | uniq -c)"; return; }
		shift 2
	done
	ok "$title"
}

E=VoodooHDASofEngine
start both	"raw\t$E:2\tMic\nnr\t$E:3\tMic (NR)\n"
start other	"raw\t$E:3\tMic\nnr\t$E:4\tMic (NR)\n"
start swapped	"nr\t$E:2\tDahili Mikrofon (Gürültü Azaltma)\nraw\t$E:3\tDahili Mikrofon\n"
start rawonly	"raw\t$E:3\tInternal Microphone\n"
start none	""
start tworaw	"raw\t$E:2\tMic\nraw\t$E:3\tMic\n"
start nronly	"nr\t$E:3\tMic (NR)\n"
wait
start setmute	"raw\t$E:2\tMic\nnr\t$E:3\tMic (NR)\n" FAIL_SET=mute
start setnr	"raw\t$E:2\tMic\nnr\t$E:3\tMic (NR)\n" FAIL_SET=nr
start recfail	"raw\t$E:3\tMic\n" FAIL_REC=$E:3
start nolog	"raw\t$E:3\tMic\n" NO_LOG=1
start badlog	"raw\t$E:3\tMic\n" "LOG_LINE=VoodooHDA SOF: error: ipc timeout"
wait

expect both	"UIDs :2 and :3 (the HP laptop): both devices"	0 "OK: no problem found" 92 $E:2 87 $E:3
expect other	"UIDs :3 and :4 (one more audio engine)"		0 "OK: no problem found" 92 $E:3 87 $E:4
expect swapped	"the driver's word counts, not the number or order"	0 "OK: no problem found" 92 $E:3 87 $E:2
expect rawonly	"voodoosofnr=0, raw at :3: only raw is recorded"	0 "OK: no problem found (raw device only)" 59 $E:3
expect rawonly	"  ... and the summary says what was not tested"	0 "NOT TESTED: noise reduction"
expect none	"no SOF device: does not run"				2 "no SOF microphone device" 0 $E:2
expect tworaw	"two raw devices: does not guess"			2 "expected one raw" 0 $E:2 0 $E:3
expect nronly	"no raw device: does not run"				2 "expected one raw" 0 $E:3
expect setmute	"mute cannot be set: not OK"				1 "sofctl mute/nr calls failed"
expect setnr	"NR strength cannot be set: not OK"			1 "20 sofctl mute/nr calls failed"
expect recfail	"recordings fail: not OK"				1 "(59 failed"
expect nolog	"kernel log empty: not OK"				1 "kernel log not readable or empty"
expect badlog	"error in the kernel log: not OK"			1 "ipc timeout"
if grep -q "^OK" "$T"/run-{setmute,setnr,recfail,nolog,badlog}/out; then bad "a failing run printed OK"; else ok "no failing run prints OK"; fi

echo
echo "$pass passed, $failed failed"
[ "$failed" = 0 ]

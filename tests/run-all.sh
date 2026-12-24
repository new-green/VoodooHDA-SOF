#!/bin/bash
# Run every tests/test-*.sh at the same time and print one line per test; the output of a failed one
# follows. The two installer tests need a Mac and a built kext / SofMicBar.app; without them they are
# listed as skipped. Exits 1 if a test failed.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
names=(); pids=(); bad=0; skipped=0
for f in "$HERE"/test-*.sh; do
	n="$(basename "$f")"
	need=""
	case "$n" in
	test-install-kext.sh)      need="$HERE/../build/VoodooHDA.kext" ;;
	test-install-sofmicbar.sh) need="$HERE/../tools/SofMicBar/build/SofMicBar.app" ;;
	esac
	if [ -n "$need" ] && { [ "$(uname -s)" != Darwin ] || [ ! -d "$need" ]; }; then
		echo "skip  $n (needs a Mac and $need)"; skipped=$((skipped + 1)); continue
	fi
	bash "$f" > "$T/$n.log" 2>&1 &
	names+=("$n"); pids+=("$!")
done
for i in "${!pids[@]}"; do
	if wait "${pids[$i]}"; then
		echo "ok    ${names[$i]}: $(tail -1 "$T/${names[$i]}.log")"
	else
		echo "FAIL  ${names[$i]}"; sed 's/^/      /' "$T/${names[$i]}.log"; bad=$((bad + 1))
	fi
done
echo "${#pids[@]} test scripts run, $bad failed, $skipped skipped"
[ "$bad" = 0 ]

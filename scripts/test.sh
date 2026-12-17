#!/bin/bash
# scripts/test.sh
# TEST_SHARDS=8 scripts/test.sh
# TEST_LIGHT=1 scripts/test.sh
# TEST_SHARD_PLAN=.build/test-shards-failed scripts/test.sh
set -uo pipefail
cd "$(dirname "$0")/.."

# Two runs in one tree share .build/test-shards: the later deletes the earlier's
# logs, and the earlier judges the later's half-written ones. A second run waits.
LOCK=.build/test.sh.lock
mkdir -p .build
waiting=0
until mkdir "$LOCK" 2>/dev/null; do
    holder=$(cat "$LOCK/pid" 2>/dev/null || true)
    if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then
        rm -rf "$LOCK"
        continue
    fi
    [ "$waiting" -eq 0 ] && echo "→ another scripts/test.sh (pid ${holder:-starting}) is running in this tree; waiting for it"
    waiting=1
    sleep 1
done
echo $$ > "$LOCK/pid"
trap 'rm -rf "$LOCK"' EXIT

SHARDS=${TEST_SHARDS:-6}
CORE_SHARDS=${TEST_CORE_SHARDS:-3}
SHARD_SECONDS=${TEST_SHARD_SECONDS:-300}
OUT=.build/test-shards
RESULTS=.build/test-results
TIMINGS=.build/test-timings.txt
started=$(date +%s)
rm -rf "$RESULTS"

build_tests() { build=$(swift build --build-tests 2>&1); }
built=1
if ! build_tests; then
    built=0
    # macOS remounts the Metal toolchain under a new path; the cached build plan keeps the old one.
    if grep -q "MetalToolchain.*No such file" <<<"$build"; then
        echo "→ the Metal toolchain moved; rebuilding the build plan"
        rm -rf .build/out/Intermediates.noindex/XCBuildData
        build_tests && built=1
    fi
fi
if [ "$built" -ne 1 ]; then
    echo "$build" | grep -E "error|warning: unreachable" | head -40
    echo "✕ the tests do not build"
    exit 1
fi
BIN=$(swift build --show-bin-path)
APP_BUNDLE="$BIN/LodestarAppTests.xctest"
CORE_BUNDLE="$BIN/LodestarCoreTests.xctest"
if [ ! -d "$APP_BUNDLE" ]; then
    ONE=$(ls -d "$BIN"/*PackageTests.xctest 2>/dev/null | head -1)
    APP_BUNDLE="$ONE"
    CORE_BUNDLE="$ONE"
fi
if [ ! -d "$APP_BUNDLE" ] || [ ! -d "$CORE_BUNDLE" ]; then
    echo "✕ no test bundles in $BIN"
    ls "$BIN" | grep -i xctest
    exit 1
fi

rm -rf "$OUT"
mkdir -p "$OUT"
swift test list --skip-build 2>/dev/null > "$OUT/tests.txt"
expected=$(wc -l < "$OUT/tests.txt" | tr -d ' ')
if [ "$expected" -eq 0 ]; then
    echo "✕ no tests found"
    exit 1
fi
if ! python3 scripts/test-results.py quarantine Tests/quarantine.txt "$OUT/tests.txt" --today "$(date +%Y-%m-%d)"; then
    echo "✕ Tests/quarantine.txt breaks its own rules (see its header)"
    exit 1
fi

if [ -n "${TEST_SHARD_PLAN:-}" ]; then
    cp "$TEST_SHARD_PLAN"/*.list "$OUT"/ || { echo "✕ no shard plan in $TEST_SHARD_PLAN"; exit 1; }
    echo "→ replaying the shard plan in $TEST_SHARD_PLAN"
else
python3 - "$OUT/tests.txt" "$TIMINGS" "$SHARDS" "$OUT" "$CORE_SHARDS" <<'PY'
import sys, heapq, os
tests, timings, n, out, cores = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4], int(sys.argv[5])
classes = sorted({line.strip().split("/")[0] for line in open(tests) if "/" in line})
known = {}
if os.path.exists(timings):
    for line in open(timings):
        seconds, name = line.split()
        known[name] = float(seconds)
app = [c for c in classes if c.startswith("LodestarAppTests.")]
core = [c for c in classes if c.startswith("LodestarCoreTests.")]
heap = [(0.0, i, []) for i in range(n)]
for c in sorted(app, key=lambda c: -known.get(c, 0.0)):
    load, i, members = heapq.heappop(heap)
    members.append(c)
    heapq.heappush(heap, (load + known.get(c, 0.5), i, members))
for load, i, members in heap:
    if members:
        open(f"{out}/app{i}.list", "w").write(",".join(members))
heap = [(0.0, i, []) for i in range(cores)]
for c in sorted(core, key=lambda c: -known.get(c, 0.0)):
    load, i, members = heapq.heappop(heap)
    members.append(c)
    heapq.heappush(heap, (load + known.get(c, 0.5), i, members))
for load, i, members in heap:
    if members:
        # The first is `core`, as it always was; the others are core1, core2.
        open(f"{out}/core{i or ''}.list", "w").write(",".join(members))
PY
fi

xctest_args=()
[ -n "${TEST_LIGHT:-}" ] && xctest_args=(-NSRequiresAquaSystemAppearance YES)

pids=()
logs=()
for list in "$OUT"/app*.list "$OUT"/core*.list; do
    name=$(basename "$list" .list)
    bundle="$APP_BUNDLE"
    case "$name" in core*) bundle="$CORE_BUNDLE" ;; esac
    xcrun xctest ${xctest_args[@]+"${xctest_args[@]}"} -XCTest "$(cat "$list")" "$bundle" > "$OUT/$name.log" 2>&1 &
    pids+=($!)
    logs+=("$OUT/$name.log")
done

failed=0
while :; do
    alive=()
    for index in "${!pids[@]}"; do
        kill -0 "${pids[$index]}" 2>/dev/null && alive+=("$index")
    done
    [ ${#alive[@]} -eq 0 ] && break
    now=$(date +%s)
    for index in "${alive[@]}"; do
        log=${logs[$index]}
        moved=$(stat -f %m "$log" 2>/dev/null || echo "$now")
        [ $((now - moved)) -lt "$SHARD_SECONDS" ] && continue
        pid=${pids[$index]}
        name=$(basename "$log" .log)
        in=$(grep -E "^Test Case .* started" "$log" | tail -1)
        echo "✕ $name has not moved in ${SHARD_SECONDS}s, in: $in"
        sample "$pid" 2 -file "$OUT/$name.hang.txt" >/dev/null 2>&1 \
            && echo "  its stack: $OUT/$name.hang.txt"
        kill -TERM "$pid" 2>/dev/null
        sleep 2
        kill -KILL "$pid" 2>/dev/null
        failed=1
    done
    sleep 0.5
done
statuses=()
for index in "${!pids[@]}"; do
    wait "${pids[$index]}" 2>/dev/null
    statuses[$index]=$?
done

for index in "${!logs[@]}"; do
    log=${logs[$index]}
    if ! grep -qE "Test Suite '(Selected tests|All tests)' (passed|failed)" "$log"; then
        died=$(grep -E "^Test Case .* (started|passed|failed|skipped)" "$log" | tail -1)
        echo "✕ $(basename "$log" .log) ended before its last test: $died"
        tail -12 "$log" | cut -c1-240
        status=${statuses[$index]:-0}
        if [ "$status" -gt 128 ] && [ "$status" -ne 137 ] && [ "$status" -ne 143 ]; then
            echo "  signal $((status - 128))"
            python3 scripts/crash-report.py --pid "${pids[$index]}" --since "$started" --wait "${CRASH_REPORT_WAIT:-30}" \
                --keep "$OUT/$(basename "$log" .log).crash.ips" || true
        fi
        failed=1
    fi
done

mkdir -p "$RESULTS"
quarantined=""
if results=$(python3 scripts/test-results.py junit --out "$RESULTS/junit.xml" --quarantine Tests/quarantine.txt "${logs[@]}"); then
    grep -E "^PROBLEM " <<<"$results" | sed 's/^PROBLEM /✕ /'
    grep -qE "^PROBLEM " <<<"$results" && failed=1
    quarantined=$(grep -E "^QUARANTINED " <<<"$results" | sed -E 's/^QUARANTINED //')
    for index in "${!logs[@]}"; do
        line=$(grep -F "LOG ${logs[$index]} " <<<"$results")
        bad=$(sed -En 's/.* failed=([0-9]+) .*/\1/p' <<<"$line")
        excused=$(sed -En 's/.* quarantined=([0-9]+)$/\1/p' <<<"$line")
        if [ "${bad:-1}" -ne 0 ] || { [ "${statuses[$index]}" -ne 0 ] && [ "${excused:-0}" -eq 0 ]; }; then
            failed=1
        fi
    done
else
    echo "✕ the results file could not be written"
    failed=1
fi

quarantine_note() {
    [ -n "$quarantined" ] || return 0
    echo ""
    echo "⚠ $(wc -l <<<"$quarantined" | tr -d ' ') quarantined test(s) failed. They do not fail the run, and each has a deadline in Tests/quarantine.txt:"
    sed 's/^/    /' <<<"$quarantined"
}

executed=0
for log in "${logs[@]}"; do
    count=$(grep -E "^\s+Executed [0-9]+ tests?" "$log" | tail -1 | sed -E 's/.*Executed ([0-9]+) test.*/\1/')
    if [ -z "$count" ] || [ "$count" -eq 0 ]; then
        echo "✕ $(basename "$log" .log) ran no tests"
        tail -5 "$log"
        failed=1
    else
        executed=$((executed + count))
    fi
done

[ "$executed" -eq "$expected" ] && cat "${logs[@]}" | python3 -c '
import re, sys, collections
seconds = collections.Counter()
for line in sys.stdin:
    m = re.search(r"Test Case .-\[(\S+) \S+\]. (?:passed|failed|skipped) \((\d+\.\d+) seconds\)", line)
    if m:
        seconds[m.group(1)] += float(m.group(2))
for name, total in seconds.most_common():
    print(f"{total:.3f} {name}")
' > "$TIMINGS.new" && [ -s "$TIMINGS.new" ] && mv "$TIMINGS.new" "$TIMINGS"

if [ "$executed" -ne "$expected" ]; then
    echo "✕ ran $executed tests of $expected listed"
    failed=1
fi

where=desk
[ -n "${CI:-}" ] && where=ci
[ -n "${LODESTAR_VM:-}" ] && where=vm
grep -hE "^Test Case '-\[\S+ \S+\]' skipped" "${logs[@]}" \
    | sed -E "s/^Test Case '-\[[A-Za-z0-9_]+\.([A-Za-z0-9_]+) ([A-Za-z0-9_]+)\]'.*/\1.\2/" | sort -u > "$OUT/skipped.txt"
skipped=$(wc -l < "$OUT/skipped.txt" | tr -d ' ')
unexpected=$(python3 - "$OUT/skipped.txt" Tests/allowed-skips.txt "$where" <<'PY'
import sys, fnmatch
skipped, allowed, where = sys.argv[1], sys.argv[2], sys.argv[3]
rules = []
for line in open(allowed):
    line = line.split("#")[0].split()
    if len(line) == 2 and line[0] in ("any", where):
        rules.append(line[1])
for name in (l.strip() for l in open(skipped)):
    if name and not any(fnmatch.fnmatchcase(name, r) for r in rules):
        print(name)
PY
)
if [ -n "$unexpected" ]; then
    echo "✕ skipped without a place in Tests/allowed-skips.txt (at the $where):"
    echo "$unexpected" | sed 's/^/    /'
    grep -hE -A1 "^Test Case .* skipped|: Test skipped" "${logs[@]}" | grep -F "$(echo "$unexpected" | head -3 | sed -E 's/.*\.//')" | head -6 | cut -c1-200
    failed=1
fi

took=$(awk -v marker="LODESTAR-TOOK-THE-KEYS" '
    /^Test Case .* started/ { test = $0; sub(/^Test Case .-\[[A-Za-z0-9_]+\./, "", test); sub(/\]. started.*/, "", test); sub(/ /, ".", test) }
    index($0, marker) == 1 { print "    " (test == "" ? "(before the first test)" : test) ": " substr($0, length(marker) + 2) }
' "${logs[@]}" | sort -u)
if [ -n "$took" ]; then
    echo "✕ a window took the keys from the person (it must not, under a test run):"
    echo "$took"
    failed=1
fi

if [ "$failed" -ne 0 ]; then
    grep -hE "error: -\[|: error: |Fatal error|exited with|signal" "${logs[@]}" | grep -v "CoreData" | head -40
    rm -rf .build/test-shards-failed && cp -R "$OUT" .build/test-shards-failed
    grep -E "^FAIL " <<<"${results:-}" | cut -c1-220 | sed 's/^FAIL /  failed: /'
    quarantine_note
    echo "✕ tests failed ($executed run, $(( $(date +%s) - started )) s; logs in $OUT, results in $RESULTS)"
    echo "  the same shards again: TEST_SHARD_PLAN=.build/test-shards-failed scripts/test.sh"
    exit 1
fi
failing=0
[ -n "$quarantined" ] && failing=$(wc -l <<<"$quarantined" | tr -d ' ')
note=""
[ "$failing" -gt 0 ] && note=", $failing failed in quarantine"
echo "✓ $((executed - skipped - failing)) tests passed, $skipped skipped as allowed$note, in $(( $(date +%s) - started )) s across $(( ${#logs[@]} )) processes"
quarantine_note

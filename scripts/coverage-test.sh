#!/usr/bin/env bash
# Tests scripts/coverage.sh's history and report commands against a stand-in for the GitHub
# CLI, so they run anywhere with bash and jq, without GitHub or a result bundle. CI runs it.
#
#   scripts/coverage-test.sh

set -euo pipefail

coverage="$(cd "$(dirname "$0")" && pwd)/coverage.sh"
failures=0

# Each scenario gets its own directory, with the stand-in gh first on PATH. It lists
# $fake/artifacts.json, and downloads run N's summary from $fake/run-N.json.
scenario() {
    fake="$(mktemp -d "${TMPDIR:-/tmp}/coverage-test.XXXXXX")"
    mkdir -p "$fake/bin"
    cat > "$fake/bin/gh" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
    "api "*) [[ -z "${FAKE_API_FAILS:-}" ]] && cat "$FAKE_GH/artifacts.json" ;;
    "run download") [[ -f "$FAKE_GH/run-$3.json" ]] && mkdir -p "$7" && cp -f "$FAKE_GH/run-$3.json" "$7/unit-coverage.json" ;;
    *) exit 1 ;;
esac
EOF
    chmod +x "$fake/bin/gh"
    echo '{"artifacts": []}' > "$fake/artifacts.json"
}

# summary <file> <commit> <covered lines> <covered functions>, out of 100 of each.
summary() {
    jq -n --arg commit "$2" --argjson lines "$3" --argjson functions "$4" '{
        commit: $commit, date: "2026-11-28T12:00:00Z",
        lines: { covered: $lines, total: 100 }, functions: { covered: $functions, total: 100 },
        folders: [{ name: "Models", lines: { covered: $lines, total: 100 }, functions: { covered: $functions, total: 100 } }]
    }' > "$1"
}

# artifact <run id> <created at> [<branch>] [<expired>] appends to the artifact listing.
artifact() {
    jq --argjson run "$1" --arg created "$2" --arg branch "${3:-main}" --argjson expired "${4:-false}" \
        '.artifacts += [{ name: "coverage-summary", created_at: $created, expired: $expired,
            workflow_run: { id: $run, head_branch: $branch } }]' \
        "$fake/artifacts.json" > "$fake/artifacts.next" && mv -f "$fake/artifacts.next" "$fake/artifacts.json"
}

run_history() {
    PATH="$fake/bin:$PATH" FAKE_GH="$fake" GITHUB_ACTIONS=true GITHUB_REPOSITORY=owner/repo \
        GITHUB_RUN_ID="${this_run:-1000}" "$coverage" history "$fake/history.jsonl"
}

check() {
    local name="$1" expected="$2" actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        echo "ok: $name"
    else
        echo "FAIL: $name"
        echo "  expected: $expected"
        echo "  actual:   $actual"
        failures=$((failures + 1))
    fi
}

commits() { jq -r '.commit' "$fake/history.jsonl" | paste -sd ' ' -; }

# Main runs that overlap can finish, and upload, in any order. The trend follows the order
# they started in, so the newest push is the baseline even when an older one finished last.
scenario
summary "$fake/run-101.json" a 10 10
summary "$fake/run-102.json" b 20 20
summary "$fake/run-103.json" c 30 30
artifact 101 2026-11-28T10:00:00Z
artifact 103 2026-11-28T10:05:00Z
artifact 102 2026-11-28T10:09:00Z
run_history >/dev/null
check "orders by run, not by when runs finished" "a b c" "$(commits)"

# Only finished runs on main that started before this one count, each once.
scenario
summary "$fake/run-101.json" main 10 10
summary "$fake/run-102.json" expired 20 20
summary "$fake/run-103.json" branch 30 30
summary "$fake/run-104.json" rerun 40 40
summary "$fake/run-1000.json" this 50 50
summary "$fake/run-1001.json" later 60 60
artifact 101 2026-11-28T10:00:00Z
artifact 102 2026-11-28T10:01:00Z main true
artifact 103 2026-11-28T10:02:00Z feature
artifact 104 2026-11-28T10:03:00Z
artifact 104 2026-11-28T10:04:00Z
artifact 1000 2026-11-28T10:05:00Z
artifact 1001 2026-11-28T10:06:00Z
run_history >/dev/null
check "skips expired, other branches, this run and later ones" "main rerun" "$(commits)"

scenario
for run in $(seq 101 112); do
    summary "$fake/run-$run.json" "c$run" 10 10
    artifact "$run" 2026-11-28T10:00:00Z
done
run_history >/dev/null
check "keeps the last ten" "c103 c104 c105 c106 c107 c108 c109 c110 c111 c112" "$(commits)"

# GitHub failing to provide coverage is a warning, never a failure.
scenario
summary "$fake/run-101.json" a 10 10
jq -n '{ commit: "empty", lines: { covered: 0, total: 0 }, functions: { covered: 0, total: 0 }, folders: [] }' > "$fake/run-103.json"
artifact 101 2026-11-28T10:00:00Z
artifact 102 2026-11-28T10:01:00Z
artifact 103 2026-11-28T10:02:00Z
output="$(run_history)" && status=0 || status=$?
check "leaves out runs it can't read" "a" "$(commits)"
check "warns about each one" "2" "$(grep -c '^::warning title=Coverage::' <<< "$output")"
check "and still succeeds" "0" "$status"

scenario
artifact 101 2026-11-28T10:00:00Z
output="$(FAKE_API_FAILS=1 run_history)" && status=0 || status=$?
check "warns when artifacts can't be listed" "::warning title=Coverage::couldn't list main's coverage, so there's no baseline" "$output"
check "with an empty history" "0" "$(wc -c < "$fake/history.jsonl" | tr -d ' ')"
check "and still succeeds" "0" "$status"

# The report compares with the history's last entry, and warns when coverage fell.
scenario
summary "$fake/now.json" now 40 50
summary "$fake/up.json" up 45 50
summary "$fake/run-101.json" a 30 30
summary "$fake/run-102.json" b 42 50
artifact 101 2026-11-28T10:00:00Z
artifact 102 2026-11-28T10:01:00Z
run_history >/dev/null
report() { GITHUB_ACTIONS=true GITHUB_STEP_SUMMARY="$fake/step-summary.md" "$coverage" report "$@"; }
check "warns when coverage fell" \
    "::warning title=Coverage::40.0% of lines (-2.0), 50.0% of functions (0.0), against main at b" \
    "$(report "$fake/now.json" "$fake/history.jsonl")"
check "writes the trend to the summary page" "a b now" \
    "$(sed -n 's/^| `\([a-z]*\)`.*/\1/p' "$fake/step-summary.md" | paste -sd ' ' -)"
check "notes when it didn't" \
    "::notice title=Coverage::45.0% of lines (+3.0), 50.0% of functions (0.0), against main at b" \
    "$(report "$fake/up.json" "$fake/history.jsonl")"
check "notes when there's no baseline" \
    "::notice title=Coverage::40.0% of lines, 50.0% of functions (no baseline from main yet)" \
    "$(report "$fake/now.json")"

# A run without coverage, so it isn't recorded.
jq -n '{ commit: "empty", lines: { covered: 0, total: 0 }, functions: { covered: 0, total: 0 }, folders: [] }' > "$fake/empty.json"
report "$fake/empty.json" >/dev/null 2>&1 && status=0 || status=$?
check "fails for a summary without coverage" "1" "$status"

echo
if [[ "$failures" -gt 0 ]]; then
    echo "$failures check(s) failed"
    exit 1
fi
echo "All checks passed"

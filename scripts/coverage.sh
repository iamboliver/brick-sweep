#!/usr/bin/env bash
# Summarises the app's test coverage and reports it against a baseline.
# See "Coverage" in docs/testing.md.
#
#   scripts/coverage.sh summary <result.xcresult>          # coverage summary as JSON
#   scripts/coverage.sh report <summary.json> [<history>]  # Markdown report
#   scripts/coverage.sh history <history>                  # main's recent coverage (CI only)
#
# A history file holds one summary per line, oldest first; its last line is the baseline
# that changes are measured against. In GitHub Actions, the report goes to the run's summary
# page and its headline becomes an annotation, a warning if coverage fell.
#
# Each push to main uploads its summary as a coverage-summary artifact. `history` downloads
# the last ten from runs on main that started before this one, in the order they started
# (which is the order they were pushed), however their runs finished. Coverage is reported,
# never enforced, so `history` warns rather than fails when GitHub can't provide them.

set -euo pipefail

# Only the app's own sources count: not the test targets, and not anything generated into
# derived data or pulled in from packages. Paths are compared ignoring case, as macOS does.
readonly TARGET="BrickSweep.app"
readonly SOURCE_DIR="BrickSweep"

repo_root="$(cd "$(dirname "$0")/.." && pwd)"

fail() {
    echo "error: $*" >&2
    exit 1
}

warn() {
    if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
        echo "::warning title=Coverage::$*"
    else
        echo "warning: $*" >&2
    fi
}

summary() {
    local result_bundle="$1"
    [[ -d "$result_bundle" ]] || fail "no result bundle at $result_bundle"
    xcrun xccov view --report --json "$result_bundle" | jq \
        --arg target "$TARGET" --arg root "$repo_root/$SOURCE_DIR/" \
        --arg commit "$(git -C "$repo_root" rev-parse --short HEAD)" --arg date "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '
        def tally: { covered: (map(.covered) | add // 0), total: (map(.total) | add // 0) };
        [.targets[] | select(.name == $target) | .files[] | select(.path | ascii_downcase | startswith($root | ascii_downcase)) | {
            folder: (.path[($root | length):] | split("/") | if length > 1 then .[0] else "(top level)" end),
            lines: { covered: .coveredLines, total: .executableLines },
            functions: { covered: ([.functions[] | select(.executionCount > 0)] | length), total: (.functions | length) }
        }]
        | {
            commit: $commit,
            date: $date,
            lines: (map(.lines) | tally),
            functions: (map(.functions) | tally),
            folders: (group_by(.folder) | map({
                name: .[0].folder,
                lines: (map(.lines) | tally),
                functions: (map(.functions) | tally)
            }))
        }'
}

# Percentages and changes, shared by the report and its headline. Changes are in percentage
# points, to one decimal place.
readonly JQ_HELPERS='
    def percent: if .total == 0 then null else .covered / .total * 100 end;
    def tenths: . * 10 | round | if . < 0 then -. else . end | "\(. / 10 | floor).\(. % 10)";
    def shown: if . == null then "-" else "\(tenths)%" end;
    def signed: (. * 10 | round) as $t | (if $t > 0 then "+" elif $t < 0 then "-" else "" end) + tenths;
    def change($base):
        if $base == null then "new"
        elif percent == null or ($base | percent) == null then "-"
        else percent - ($base | percent) | signed end;
    def cell: "\(percent | shown) (\(.covered)/\(.total))";
    def row($name; $base; $compare):
        "| \($name) | \(.lines | cell) |"
        + (if $compare then " \(.lines | change($base.lines)) |" else "" end)
        + " \(.functions | cell) |"
        + (if $compare then " \(.functions | change($base.functions)) |" else "" end);
'

report() {
    local current="$1" history_file="${2:-}" history="[]"
    [[ -s "$current" ]] || fail "no coverage summary at $current"
    jq -e '.lines.total > 0' "$current" >/dev/null 2>&1 || fail "$current has no coverage in it"
    if [[ -n "$history_file" && -s "$history_file" ]]; then
        history="$(jq -cs . "$history_file" 2>/dev/null)" || {
            echo "warning: ignoring unreadable coverage history $history_file" >&2
            history="[]"
        }
    fi

    local markdown
    markdown="$(jq -r --argjson history "$history" "$JQ_HELPERS"'
        ($history | last) as $base
        | ($base != null) as $compare
        | . as $now
        | "### Coverage", "",
          "**\(.lines | percent | shown)** of lines and **\(.functions | percent | shown)** of functions in the app are covered by this run."
            + (if $compare
              then " Changes are in percentage points against main at `\($base.commit)`."
              else " There is no coverage from main to compare against yet." end),
          "",
          if $compare
          then "| Folder | Lines | Change | Functions | Change |", "|-|-:|-:|-:|-:|"
          else "| Folder | Lines | Functions |", "|-|-:|-:|" end,
          (.folders[] | . as $folder
            | row(.name; $base.folders // [] | map(select(.name == $folder.name)) | first; $compare)),
          row("**All**"; $base; $compare),
          if $compare then
            "", "#### Trend on main", "",
            "| Commit | Date | Lines | Functions |", "|-|-|-:|-:|",
            ($history[-10:][], $now | "| `\(.commit)`\(if . == $now then " (this run)" else "" end) | \(.date[:10]) | \(.lines | percent | shown) | \(.functions | percent | shown) |")
          else empty end
        ' "$current")"

    if [[ -z "${GITHUB_STEP_SUMMARY:-}" ]]; then
        printf '%s\n' "$markdown"
        return
    fi

    # Coverage falling is worth a warning on the pull request, but it doesn't fail the check.
    printf '%s\n' "$markdown" >> "$GITHUB_STEP_SUMMARY"
    jq -r --argjson history "$history" "$JQ_HELPERS"'
        ($history | last) as $base
        | if $base == null then
            "::notice title=Coverage::\(.lines | percent | shown) of lines, \(.functions | percent | shown) of functions (no baseline from main yet)"
          else
            (.lines | change($base.lines)) as $lines
            | (.functions | change($base.functions)) as $functions
            | (if [$lines, $functions] | any(startswith("-") and . != "-") then "warning" else "notice" end) as $level
            | "::\($level) title=Coverage::\(.lines | percent | shown) of lines (\($lines)), \(.functions | percent | shown) of functions (\($functions)), against main at \($base.commit)"
          end' "$current"
}

history() {
    local history_file="$1"
    : > "$history_file"
    [[ -n "${GITHUB_REPOSITORY:-}" && -n "${GITHUB_RUN_ID:-}" ]] ||
        fail "history needs GITHUB_REPOSITORY and GITHUB_RUN_ID, as set in GitHub Actions"

    local runs
    if ! runs="$(gh api "repos/$GITHUB_REPOSITORY/actions/artifacts?name=coverage-summary&per_page=100" |
        jq -r --argjson this_run "$GITHUB_RUN_ID" '
            [.artifacts[] | select((.expired | not) and .workflow_run.head_branch == "main"
                and .workflow_run.id < $this_run)]
            | unique_by(.workflow_run.id) | .[-10:][] | .workflow_run.id')"; then
        warn "couldn't list main's coverage, so there's no baseline"
        return 0
    fi

    local run downloads="$history_file.runs"
    for run in $runs; do
        if gh run download "$run" --name coverage-summary --dir "$downloads/$run" >/dev/null 2>&1 &&
            jq -ce 'select(.lines.total > 0)' "$downloads/$run/unit-coverage.json" >> "$history_file" 2>/dev/null; then
            continue
        fi
        warn "couldn't read the coverage from run $run, so it's left out"
    done
}

case "${1:-}" in
    summary) [[ $# == 2 ]] || fail "usage: $0 summary <result.xcresult>"; summary "$2" ;;
    report) [[ $# == 2 || $# == 3 ]] || fail "usage: $0 report <summary.json> [<history>]"; report "$2" "${3:-}" ;;
    history) [[ $# == 2 ]] || fail "usage: $0 history <history>"; history "$2" ;;
    *) fail "usage: $0 summary <result.xcresult> | report <summary.json> [<history>] | history <history>" ;;
esac

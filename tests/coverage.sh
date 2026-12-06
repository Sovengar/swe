#!/usr/bin/env bash
# coverage.sh — the `swe coverage` suite. The verb owns the range and the spec;
# the mapping belongs to the review tool, so the tool is a fake here and the
# assertions are about what swe hands it and what swe reports back.
#
# Run with: bash tests/coverage.sh   (exits non-zero if any case fails)

set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
ROOT=$(dirname "$HERE")
ENTRY="$ROOT/swe.sh"

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@e GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@e

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
check() { if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1 (expected [$2] got [$3])"; fi; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/swe-coverage.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

WORK="$tmp/work"
mkdir -p "$WORK"
git -C "$WORK" init -q -b main
printf 'x\n' >"$WORK/a.txt"
git -C "$WORK" add . && git -C "$WORK" commit -qm init
HEAD_SHA=$(git -C "$WORK" rev-parse HEAD)

FAKE_DIR="$tmp/fake"
mkdir -p "$FAKE_DIR"
FAKE="$tmp/fake-mechanism.sh"
cat >"$FAKE" <<'EOF'
mechanism_destination() { printf '{"repository":"o/r","integration_base":"%s"}\n' "${FAKE_BASE:-base}"; }
EOF

REVIEW="$tmp/fake-review"
cat >"$REVIEW" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >"$REVIEW_ARGS"
[[ ! -f $REVIEW_FAIL ]] || { printf 'boom\n' >&2; exit 1; }
if [[ " $* " == *" --markdown "* ]]; then printf '| Requirement | Verdict |\n'; else printf '{"rows":[{"verdict":"missing"}]}\n'; fi
EOF
chmod +x "$REVIEW"

run() { # run [args...] ; sets RUN_OUT/RUN_RC
  RUN_OUT=$(cd "$WORK" && SWE_CHANGE_MECHANISM="$FAKE" FAKE_BASE="$BASE_SHA" \
    SWE_REVIEW_BIN="${REVIEW_BIN:-$REVIEW}" REVIEW_ARGS="$tmp/args" REVIEW_FAIL="$tmp/review.fail" \
    bash "$ENTRY" coverage "$@" 2>/dev/null)
  RUN_RC=$?
}

one_json_line() { [[ $(printf '%s\n' "$RUN_OUT" | wc -l) -eq 1 ]] && printf '%s' "$RUN_OUT" | jq -e . >/dev/null 2>&1; }

BASE_SHA=deadbeef
mkdir -p "$WORK/docs/planning/0001-feature-a"
printf 'Feature: A\n\n  Scenario: one\n    Then it works\n' >"$WORK/docs/planning/0001-feature-a/behavior.feature"

echo "=== C1. markdown and range ==="
run
if [[ $RUN_RC -eq 0 ]] && one_json_line; then ok "coverage emits one JSON line"; else bad "coverage output ($RUN_OUT)"; fi
check "range is base..head" "deadbeef..$HEAD_SHA" "$(printf '%s' "$RUN_OUT" | jq -r .range)"
check "spec auto-discovered" "docs/planning/0001-feature-a/behavior.feature" "$(printf '%s' "$RUN_OUT" | jq -r .spec)"
check "markdown travels back" "| Requirement | Verdict |" "$(printf '%s' "$RUN_OUT" | jq -r .markdown)"
check "review got --from/--to" "1" "$(grep -c -- "--from deadbeef --to $HEAD_SHA" "$tmp/args")"

echo "=== C2. json format ==="
run --format json
check "report is embedded" "missing" "$(printf '%s' "$RUN_OUT" | jq -r '.report.rows[0].verdict')"

echo "=== C3. explicit spec ==="
run --spec docs/planning/0001-feature-a
check "explicit spec honoured" "docs/planning/0001-feature-a" "$(printf '%s' "$RUN_OUT" | jq -r .spec)"

echo "=== C4. spec refusals ==="
mkdir -p "$WORK/docs/planning/0002-feature-b"
printf 'Feature: B\n' >"$WORK/docs/planning/0002-feature-b/behavior.feature"
run
check "ambiguous specs refuse" "COVERAGE_SPEC_AMBIGUOUS" "$(printf '%s' "$RUN_OUT" | jq -r .reason)"
check "candidates listed" "2" "$(printf '%s' "$RUN_OUT" | jq -r '.candidates | length')"
rm -rf "$WORK/docs/planning/0002-feature-b"

echo "=== C5. failures ==="
REVIEW_BIN="$tmp/does-not-exist" run
check "missing tool refuses" "COVERAGE_REVIEW_BINARY_MISSING" "$(printf '%s' "$RUN_OUT" | jq -r .reason)"
touch "$tmp/review.fail"
run
check "tool failure surfaces" "COVERAGE_FAILED" "$(printf '%s' "$RUN_OUT" | jq -r .reason)"
check "detail kept" "boom" "$(printf '%s' "$RUN_OUT" | jq -r .detail)"
rm -f "$tmp/review.fail"

echo "=== C6. usage ==="
run --bogus >/dev/null 2>&1
[[ $RUN_RC -eq 1 ]] && ok "unknown argument fails" || bad "unknown argument exit=$RUN_RC"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[[ $fail -eq 0 ]]

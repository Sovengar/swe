#!/usr/bin/env bash
# coverage.sh — semantic requirement coverage for this change.
#
# Two facts, one owner each. The DOMAIN owns the range: the integration base the
# mechanism reports and the current head, so the caller never assembles it. The
# TOOL owns the mapping: `review coverage` (review-tui) reads a swe spec and
# answers which tests pin each scenario. Nothing here parses a spec, matches a
# test or reads a ticket.
#
# The spec is the one swe itself produced: docs/planning/<slug>/behavior.feature.
# With no --spec, the single planning feature is used; zero or several candidates
# is a refusal with the list, never a guess.

swe_source_once core.sh change/common.sh

# Sets COVERAGE_SPEC. It must not live in a command substitution: fail() exits
# the process, and an exit inside $( ) would leave the caller running with an
# empty spec, which reads as coverage of nothing.
_coverage_default_spec() {
  local f
  local -a found=()
  while IFS= read -r f; do found+=("$f"); done < <(
    find docs/planning -type f -name behavior.feature 2>/dev/null | LC_ALL=C sort
  )
  case ${#found[@]} in
    1) COVERAGE_SPEC=${found[0]} ;;
    0)
      fail "COVERAGE_SPEC_REQUIRED" '{"hint":"pass --spec <behavior.feature|planning dir>"}'
      ;;
    *)
      fail "COVERAGE_SPEC_AMBIGUOUS" \
        "$(printf '%s\n' "${found[@]}" | jq -R . | jq -sc '{candidates: .}')"
      ;;
  esac
}

cmd_coverage() {
  local spec='' format=markdown bin=${SWE_REVIEW_BIN:-review}
  while [[ $# -gt 0 ]]; do
    case $1 in
      --spec) spec=${2-}; shift 2 ;;
      --format) format=${2-}; shift 2 ;;
      --json) format=json; shift ;;
      --markdown) format=markdown; shift ;;
      -h | --help) change_usage ;;
      *) fail "unknown_argument_$1" ;;
    esac
  done
  case $format in markdown | json) ;; *) fail "COVERAGE_FORMAT_INVALID" ;; esac

  change_resolve_destination

  local head=''
  head=$(git rev-parse HEAD 2>/dev/null) || fail "COVERAGE_HEAD_UNKNOWN"
  command -v "$bin" >/dev/null 2>&1 ||
    fail "COVERAGE_REVIEW_BINARY_MISSING" '{"hint":"install review-tui: make -C <repo> install"}'

  if [[ -z $spec ]]; then
    COVERAGE_SPEC=''
    _coverage_default_spec
    spec=$COVERAGE_SPEC
  fi
  local range="$DEST_BASE..$head" out='' rc=0
  if [[ $format == json ]]; then
    out=$("$bin" coverage --spec "$spec" --from "$DEST_BASE" --to "$head" 2>&1) || rc=$?
  else
    out=$("$bin" coverage --spec "$spec" --from "$DEST_BASE" --to "$head" --markdown 2>&1) || rc=$?
  fi
  if ((rc != 0)); then
    jq -nc --arg range "$range" --arg spec "$spec" --arg detail "$out" \
      '{ok: false, reason: "COVERAGE_FAILED", range: $range, spec: $spec,
        detail: $detail, warnings: []}'
    exit 1
  fi

  if [[ $format == json ]]; then
    printf '%s' "$out" | jq -e . >/dev/null 2>&1 || {
      jq -nc --arg range "$range" --arg spec "$spec" \
        '{ok: false, reason: "COVERAGE_OUTPUT_NOT_JSON", range: $range,
          spec: $spec, warnings: []}'
      exit 1
    }
    jq -nc --arg range "$range" --arg spec "$spec" --argjson report "$out" \
      '{ok: true, range: $range, spec: $spec, report: $report}'
    exit 0
  fi

  jq -nc --arg range "$range" --arg spec "$spec" --arg markdown "$out" \
    '{ok: true, range: $range, spec: $spec, markdown: $markdown}'
  exit 0
}

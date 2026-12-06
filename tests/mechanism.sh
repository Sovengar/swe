#!/usr/bin/env bash
# mechanism.sh — the working-environment MECHANISM seam
# (docs/planning/0001-worktree-mechanism/behavior.feature).
#
# The seam has to be provable without a real GitButler project and without a real
# worktrunk install, so both drivers are FAKE binaries on PATH here: they record
# every invocation and do the one thing git actually needs (a linked worktree), or
# refuse, on demand. That is what lets these tests assert the SHAPE of the call as
# well as the effect.
#
# Run with: bash tests/mechanism.sh   (exits non-zero if any case fails)

set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
ROOT=$(dirname "$HERE")
LIB="$ROOT/lib"
ENTRY="$ROOT/swe.sh"

if ! command -v git >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
  echo "SKIP  mechanism: requires git + jq"
  exit 0
fi

# Determinism: no prompts, no pagers, no visual surface, no user/global git
# config inside the throwaway repositories.
export GIT_TERMINAL_PROMPT=0 GIT_PAGER=cat PAGER=cat CI=true
export HERDR_ENV=
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@e
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@e
unset SWE_WORKTREE_BACKEND

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
check() { # check <label> <expected> <actual>
  if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1 (expected [$2] got [$3])"; fi
}
contains() { # contains <label> <needle> <haystack>
  if [[ $3 == *"$2"* ]]; then ok "$1"; else bad "$1 (missing [$2] in [$3])"; fi
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/swe-mechanism.XXXXXX")
cleanup() {
  local rc=$? d w
  for d in "$tmp"/repo*; do
    [[ -d $d ]] || continue
    while IFS= read -r w; do
      [[ -n $w && $w != "$d" ]] || continue
      git -C "$d" worktree remove --force "$w" >/dev/null 2>&1 || true
    done < <(git -C "$d" worktree list --porcelain 2>/dev/null | awk '/^worktree /{print $2}')
  done
  rm -rf "$tmp"
  exit "$rc"
}
trap cleanup EXIT

FAKE="$tmp/fake"
mkdir -p "$FAKE"

# --- the fakes --------------------------------------------------------------

# 'but': answers the project probe, records every call, and either makes a real
# linked worktree (so 'ensure' can validate it) or refuses on demand.
cat >"$FAKE/but" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${BUT_LOG:-/dev/null}"
case ${1:-} in
  config)
    [[ -z ${BUT_NO_TARGET:-} ]] || exit 1
    printf 'Target Branch:\n\n  main\n'
    exit 0
    ;;
  worktree)
    shift
    verb=${1:-}; shift || true
    case $verb in
      new)
        branch=${1:-}; shift || true
        base=''
        while [[ $# -gt 0 ]]; do
          case $1 in
            -A) base=${2:-}; shift 2 ;;
            *)  shift ;;
          esac
        done
        [[ -z ${BUT_NEW_FAIL:-} ]] || { printf 'but: refusing\n' >&2; exit 1; }
        path="$BUT_ROOT/$(printf '%s' "$branch" | tr '/' '-')"
        mkdir -p "$BUT_ROOT"
        if git show-ref --verify --quiet "refs/heads/$branch"; then
          git worktree add -q "$path" "$branch" || exit 1
        else
          git worktree add -q -b "$branch" "$path" "${base:-main}" || exit 1
        fi
        printf '{\n  "name": "%s",\n  "path": "%s",\n  "refName": "refs/heads/%s",\n  "base": "deadbeef"\n}\n' \
          "$branch" "$path" "$branch"
        ;;
      remove)
        path=''
        for a in "$@"; do case $a in -f|--json) ;; *) path=$a ;; esac; done
        [[ -z ${BUT_REMOVE_NOOP:-} ]] || exit 0
        git worktree remove --force "$path" || exit 1
        printf '{\n  "name": "%s"\n}\n' "$(basename "$path")"
        ;;
      *) exit 1 ;;
    esac
    ;;
  *) exit 1 ;;
esac
EOF

# 'wt': the historical driver, same discipline.
cat >"$FAKE/wt" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${WT_LOG:-/dev/null}"
[[ ${1:-} == --yes ]] && shift
verb=${1:-}; shift || true
case $verb in
  switch)
    create=false; branch=''; base=''
    while [[ $# -gt 0 ]]; do
      case $1 in
        --create) create=true; shift ;;
        --base)   base=${2:-}; shift 2 ;;
        --*)      shift ;;
        *)        branch=$1; shift ;;
      esac
    done
    [[ -z ${WT_NEW_FAIL:-} ]] || { printf 'wt: refusing\n' >&2; exit 1; }
    path="$WT_ROOT/$(printf '%s' "$branch" | tr '/' '-')"
    mkdir -p "$WT_ROOT"
    if [[ $create == true ]]; then
      git worktree add -q -b "$branch" "$path" "${base:-main}" || exit 1
    else
      git worktree add -q "$path" "$branch" || exit 1
    fi
    printf '{"path":"%s","branch":"%s"}\n' "$path" "$branch"
    ;;
  remove)
    path=''
    for a in "$@"; do case $a in --*) ;; *) path=$a ;; esac; done
    [[ -z ${WT_REMOVE_NOOP:-} ]] || exit 0
    git worktree remove --force "$path" || exit 1
    ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$FAKE/but" "$FAKE/wt"

# --- fixtures ---------------------------------------------------------------

new_repo() { # new_repo <name> -> path
  local dir="$tmp/repo$1"
  mkdir -p "$dir"
  (
    cd "$dir" || exit 1
    git init -q -b main .
    printf 'seed\n' >seed.txt
    git add seed.txt
    git commit -qm init
  )
  printf '%s\n' "$dir"
}

# ---------------------------------------------------------------------------
echo "=== 1. no driver command outside the adapter ==="
# ---------------------------------------------------------------------------
# Only the mechanism file may name the drivers it drives. The READ side stays in
# git.sh, which owns git's own vocabulary for looking a checkout up.
drivers=$(cd "$ROOT" && grep -rlE '(^|[^A-Za-z0-9_$])wt[[:space:]]|but worktree' lib \
          --include='*.sh' | grep -vx 'lib/we-mechanism.sh' | tr '\n' ' ')
check "the driver vocabulary lives only in we-mechanism.sh" "" "$drivers"
gitprobe=$(cd "$ROOT" && grep -rlE 'git worktree' lib --include='*.sh' \
           | grep -vx -e 'lib/we-mechanism.sh' -e 'lib/git.sh' | tr '\n' ' ')
check "git worktree stays in the seam and the read adapter" "" "$gitprobe"
contains "workspace.sh calls we_create" "we_create " "$(cat "$LIB/workspace.sh")"
contains "workspace.sh calls we_for_branch" "we_for_branch " "$(cat "$LIB/workspace.sh")"
contains "workspace.sh calls we_remove" "we_remove " "$(cat "$LIB/workspace.sh")"

# ---------------------------------------------------------------------------
echo "=== 2. auto-detection in a GitButler repository ==="
# ---------------------------------------------------------------------------
repo=$(new_repo 2)
export BUT_LOG="$tmp/but.log" WT_LOG="$tmp/wt.log" BUT_ROOT="$tmp/we-but" WT_ROOT="$tmp/we-wt"
: >"$BUT_LOG"
mech=$(cd "$repo" && PATH="$FAKE:$PATH" SWE_LIB="$LIB" bash -c \
  '. "$SWE_LIB/core.sh"; _SWE_SOURCED=(core.sh); . "$SWE_LIB/we-mechanism.sh"; we_mechanism')
check "a GitButler project resolves to but" "but" "$mech"
contains "detection asked but for its target" "config target" "$(cat "$BUT_LOG")"
check "detection never ran but setup" "0" "$(grep -c '^setup' "$BUT_LOG" || true)"

# ---------------------------------------------------------------------------
echo "=== 3. auto-detection falls back to git ==="
# ---------------------------------------------------------------------------
mech=$(cd "$repo" && PATH="$FAKE:$PATH" BUT_NO_TARGET=1 SWE_LIB="$LIB" bash -c \
  '. "$SWE_LIB/core.sh"; _SWE_SOURCED=(core.sh); . "$SWE_LIB/we-mechanism.sh"; we_mechanism')
check "no GitButler project resolves to git" "git" "$mech"
# And a machine without the binary at all: a PATH that holds nothing but bash.
nobin="$tmp/nobin"
mkdir -p "$nobin"
ln -sf "$(command -v bash)" "$nobin/bash"
mech=$(cd "$repo" && PATH="$nobin" SWE_LIB="$LIB" bash -c \
  '. "$SWE_LIB/core.sh"; _SWE_SOURCED=(core.sh); . "$SWE_LIB/we-mechanism.sh"; we_mechanism')
check "no but on PATH resolves to git" "git" "$mech"

# ---------------------------------------------------------------------------
echo "=== 4. the override always wins ==="
# ---------------------------------------------------------------------------
mech=$(cd "$repo" && PATH="$FAKE:$PATH" SWE_WORKTREE_BACKEND=git SWE_LIB="$LIB" \
  bash -c '. "$SWE_LIB/core.sh"; _SWE_SOURCED=(core.sh); . "$SWE_LIB/we-mechanism.sh"; we_mechanism')
check "explicit git beats a GitButler project" "git" "$mech"
mech=$(cd "$repo" && PATH="$FAKE:$PATH" BUT_NO_TARGET=1 SWE_WORKTREE_BACKEND=but \
  SWE_LIB="$LIB" bash -c '. "$SWE_LIB/core.sh"; _SWE_SOURCED=(core.sh); . "$SWE_LIB/we-mechanism.sh"; we_mechanism')
check "explicit but beats a plain repository" "but" "$mech"

out=$(cd "$repo" && PATH="$FAKE:$PATH" SWE_WORKTREE_BACKEND=jujutsu \
  bash "$ENTRY" ensure --type feature --slug demo 2>/dev/null)
rc=$?
check "unsupported override exits non-zero" "1" "$rc"
check "unsupported override keeps one line" "1" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
check "unsupported override reason" "worktree_backend_unsupported" \
  "$(printf '%s' "$out" | jq -r .reason)"
check "unsupported override is not ok" "false" "$(printf '%s' "$out" | jq -r .ok)"
check "unsupported override names the value" "jujutsu" \
  "$(printf '%s' "$out" | jq -r .backend)"

# ---------------------------------------------------------------------------
echo "=== 5. create through the but mechanism ==="
# ---------------------------------------------------------------------------
: >"$BUT_LOG"; : >"$WT_LOG"
out=$(cd "$repo" && PATH="$FAKE:$PATH" bash "$ENTRY" ensure --type feature --slug butcreate 2>/dev/null)
check "but create is ok" "true" "$(printf '%s' "$out" | jq -r .ok)"
we=$(printf '%s' "$out" | jq -r .workingEnvironment)
check "but create prints the worktree path" "$BUT_ROOT/feat-butcreate" "$we"
contains "but create passes branch and base" "worktree new feat/butcreate -A main --json" \
  "$(cat "$BUT_LOG")"
check "but create ran no wt command" "" "$(cat "$WT_LOG")"
check "but create has no fallback warning" "" \
  "$(printf '%s' "$out" | jq -r '[.warnings[] | select(. == "worktree_backend_fell_back")] | join(",")')"

# An existing branch is its own start point: -A must be absent.
git -C "$repo" branch feat/butexisting main
: >"$BUT_LOG"
we=$(cd "$repo" && PATH="$FAKE:$PATH" SWE_LIB="$LIB" SWE_WORKTREE_BACKEND=but \
  bash -c '. "$SWE_LIB/core.sh"; _SWE_SOURCED=(core.sh); . "$SWE_LIB/we-mechanism.sh"; we_create feat/butexisting main')
check "existing branch create prints a path" "$BUT_ROOT/feat-butexisting" "$we"
check "existing branch create omits -A" "worktree new feat/butexisting --json" "$(cat "$BUT_LOG")"

# ---------------------------------------------------------------------------
echo "=== 6. create through the git mechanism ==="
# ---------------------------------------------------------------------------
gitrepo=$(new_repo 6)
: >"$BUT_LOG"; : >"$WT_LOG"
out=$(cd "$gitrepo" && PATH="$FAKE:$PATH" BUT_NO_TARGET=1 \
  bash "$ENTRY" ensure --type feature --slug gitcreate 2>/dev/null)
check "git create is ok" "true" "$(printf '%s' "$out" | jq -r .ok)"
check "git create prints the worktree path" "$WT_ROOT/feat-gitcreate" \
  "$(printf '%s' "$out" | jq -r .workingEnvironment)"
contains "git create keeps the wt create command" \
  "--yes switch --create feat/gitcreate --no-cd --format=json --base main" "$(cat "$WT_LOG")"
check "git create ran no but worktree command" "" \
  "$(grep 'worktree new' "$BUT_LOG" || true)"
check "git create has no fallback warning" "0" \
  "$(printf '%s' "$out" | jq '[.warnings[] | select(. == "worktree_backend_fell_back")] | length')"

# ---------------------------------------------------------------------------
echo "=== 7. a failing mechanism falls back instead of failing the run ==="
# ---------------------------------------------------------------------------
fallrepo=$(new_repo 7)
: >"$BUT_LOG"; : >"$WT_LOG"
out=$(cd "$fallrepo" && PATH="$FAKE:$PATH" BUT_NEW_FAIL=1 \
  bash "$ENTRY" ensure --type feature --slug falldemo 2>/dev/null)
check "fallback still succeeds" "true" "$(printf '%s' "$out" | jq -r .ok)"
check "fallback used the git mechanism" "$WT_ROOT/feat-falldemo" \
  "$(printf '%s' "$out" | jq -r .workingEnvironment)"
check "fallback names the warning" "worktree_backend_fell_back" \
  "$(printf '%s' "$out" | jq -r '.warnings | join(",")')"
contains "fallback did try but first" "worktree new feat/falldemo -A main --json" \
  "$(cat "$BUT_LOG")"
contains "fallback then ran wt" "--yes switch --create feat/falldemo" "$(cat "$WT_LOG")"

# ---------------------------------------------------------------------------
echo "=== 8. removal goes through the same seam ==="
# ---------------------------------------------------------------------------
: >"$BUT_LOG"; : >"$WT_LOG"
out=$(cd "$repo" && PATH="$FAKE:$PATH" SWE_WORKTREE_BACKEND=but \
  bash "$ENTRY" remove --branch feat/butcreate 2>/dev/null)
check "but remove is ok" "true" "$(printf '%s' "$out" | jq -r .ok)"
check "but remove reports removed" "true" "$(printf '%s' "$out" | jq -r .removed)"
contains "but remove asked the owner for the path" "worktree remove -f $BUT_ROOT/feat-butcreate" \
  "$(cat "$BUT_LOG")"
check "but remove ran no wt command" "" "$(cat "$WT_LOG")"
check "but remove left no path" "false" "$([[ -e $BUT_ROOT/feat-butcreate ]] && echo true || echo false)"

# Idempotent by contract: the goal state is "that path is not there".
rc=0
( cd "$repo" && SWE_LIB="$LIB" SWE_WORKTREE_BACKEND=but \
  bash -c '. "$SWE_LIB/core.sh"; _SWE_SOURCED=(core.sh); . "$SWE_LIB/we-mechanism.sh"; we_remove /nonexistent/path' ) || rc=$?
check "removing a gone path succeeds" "0" "$rc"

# The same seam, the other mechanism: whoever owns the path is the one asked.
gitremove=$(new_repo 8)
: >"$WT_LOG"; : >"$BUT_LOG"
out=$(cd "$gitremove" && PATH="$FAKE:$PATH" BUT_NO_TARGET=1 \
  bash "$ENTRY" ensure --type feature --slug gitremove >/dev/null 2>&1; true)
out=$(cd "$gitremove" && PATH="$FAKE:$PATH" BUT_NO_TARGET=1 \
  bash "$ENTRY" remove --branch feat/gitremove 2>/dev/null)
check "git remove is ok" "true" "$(printf '%s' "$out" | jq -r .ok)"
check "git remove asked git-owner for the path" "true" \
  "$([[ $(grep -c -- "--yes remove --no-delete-branch -f $WT_ROOT/feat-gitremove" "$WT_LOG") -gt 0 ]] && echo true || echo false)"
check "git remove left no path" "false" "$([[ -e $WT_ROOT/feat-gitremove ]] && echo true || echo false)"

# A surviving path is still a failure: the adapter says ok, the filesystem does not.
( cd "$repo" && PATH="$FAKE:$PATH" SWE_WORKTREE_BACKEND=but \
  bash "$ENTRY" ensure --type feature --slug survive >/dev/null 2>&1 )
survivor="$BUT_ROOT/feat-survive"
out=$(cd "$repo" && PATH="$FAKE:$PATH" SWE_WORKTREE_BACKEND=but BUT_REMOVE_NOOP=1 \
  bash "$ENTRY" remove --branch feat/survive 2>/dev/null)
rc=$?
check "surviving path fails the removal" "1" "$rc"
check "surviving path is not ok" "false" "$(printf '%s' "$out" | jq -r .ok)"
check "surviving path reason" "working_environment_remove_rejected" \
  "$(printf '%s' "$out" | jq -r .reason)"
check "surviving path is still on disk" "true" "$([[ -e $survivor ]] && echo true || echo false)"

# ---------------------------------------------------------------------------
echo "=== 9. lookup and detached checkouts stay mechanism-neutral ==="
# ---------------------------------------------------------------------------
# A checkout made by either mechanism is a linked git worktree, so the lookup
# answers without knowing which one wrote it.
lookrepo=$(new_repo 9)
git -C "$lookrepo" worktree add -q -b feat/lookup "$tmp/look-we" main
found=$(cd "$lookrepo" && SWE_LIB="$LIB" SWE_WORKTREE_BACKEND=but \
  bash -c '. "$SWE_LIB/core.sh"; _SWE_SOURCED=(core.sh); . "$SWE_LIB/we-mechanism.sh"; we_for_branch feat/lookup')
check "we_for_branch finds the path under any mechanism" "$tmp/look-we" "$found"

git -C "$lookrepo" worktree add -q --detach "$tmp/detached-we" main
det=$(cd "$lookrepo" && SWE_LIB="$LIB" bash -c \
  '. "$SWE_LIB/core.sh"; _SWE_SOURCED=(core.sh); . "$SWE_LIB/we-mechanism.sh"; detached_working_environments' 2>/dev/null)
check "a detached checkout is still reported as such" "$tmp/detached-we" "$det"
missing=$(cd "$lookrepo" && SWE_LIB="$LIB" bash -c \
  '. "$SWE_LIB/core.sh"; _SWE_SOURCED=(core.sh); . "$SWE_LIB/we-mechanism.sh"; we_for_branch feat/nope' 2>/dev/null)
check "a branch with no checkout answers nothing" "" "$missing"

echo
printf '%d/%d passed\n' "$pass" "$((pass + fail))"
[[ $fail -eq 0 ]]

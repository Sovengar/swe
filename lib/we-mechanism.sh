#!/usr/bin/env bash
# we-mechanism.sh — the working-environment MECHANISM seam. swe answers WHERE a
# run happens; this file is the only one that answers HOW the checkout is made.
#
# Every mutating driver command lives behind one of four verbs — we_mechanism,
# we_create, we_remove, we_for_branch — so the branching strategy of the
# version-control driver stops leaking into the isolation axis. Callers (and the
# JSON contract) speak only of a working environment.
#
# Two mechanisms ship:
#   git  worktrunk (`wt`), the historical default: the checkout is a linked
#        worktree and wt makes it.
#   but  GitButler 0.23's own worktree commands, used when the repository is a
#        GitButler project and its binary is on PATH.
#
# The READ side stays in git.sh: whatever creates a checkout, git's own
# `worktree list` can look it up, so a lookup never has to guess the mechanism
# that wrote it.

swe_source_once core.sh git.sh

# --- the GitButler project probe -------------------------------------------

# A probe answers with a ref that may carry a remote prefix: `origin/main` from
# git and `gb-local/main` from but's local pseudo-remote. A run's base is the
# branch, never the remote it happens to be fetched through.
_run_base_strip_remote() { # <ref>
  local ref=$1
  case $ref in
    */*) printf '%s' "${ref#*/}" ;;
    *)   printf '%s' "$ref" ;;
  esac
}

# The GitButler target when but can answer for this repository. `but config
# target` prints a human block, not a bare ref, so take the first line that
# looks like a branch (a URL, a label with spaces or a colon is not one) and
# strip the remote it is spelled with. Any failure — but missing, not a
# workspace, config unreadable — prints nothing and is the caller's cue to fall
# through; no probe here may fail the run.
_but_target_branch() {
  command -v but >/dev/null 2>&1 || return 1
  local out='' line=''
  out=$(but config target 2>/dev/null) || return 1
  while IFS= read -r line; do
    line=${line#"${line%%[![:space:]]*}"}
    line=${line%"${line##*[![:space:]]}"}
    [[ -n $line ]] || continue
    [[ $line =~ ^[A-Za-z0-9._/-]+$ ]] || continue
    _run_base_strip_remote "$line"
    return 0
  done <<< "$out"
  return 1
}

# True when this repository has a GitButler project but can answer for. The
# detection below and the base resolution above ask the SAME question through the
# same probe, so "this is a GitButler repository" cannot mean two things.
# `but setup` is never run: since 0.23 it is a no-op and mutating the repository
# just to ask it a question would be a side effect the caller never asked for.
_we_gitbutler_project() {
  _but_target_branch >/dev/null 2>&1
}

# --- selection --------------------------------------------------------------

# Name of the mechanism this run uses: `git` or `but`. SWE_WORKTREE_BACKEND is
# the operator override (auto|git|but, default auto); anything else is a caller
# error, never silently ignored.
#
# The unsupported case calls fail(), which prints the one-line JSON contract and
# exits 1. A caller that needs the VALUE must capture it in a command
# substitution and forward the captured line — see cmd_ensure — because that is
# the only way the refusal stays the only thing on stdout.
we_mechanism() {
  local wanted=${SWE_WORKTREE_BACKEND:-auto}
  case $wanted in
    ''|auto)
      if _we_gitbutler_project; then printf 'but\n'; else printf 'git\n'; fi
      ;;
    git|but) printf '%s\n' "$wanted" ;;
    *)
      fail "worktree_backend_unsupported" \
        "$(jq -nc --arg b "$wanted" \
             '{backend: $b, supported: ["auto", "git", "but"]}')"
      ;;
  esac
}

# The toolchain the resolved mechanism needs, and the one refusal a caller
# cannot get past: an unsupported SWE_WORKTREE_BACKEND is a caller error, not a
# reason to guess. Called by the lifecycle verbs, never by an adapter.
_we_require_toolchain() {
  local mechanism=''
  mechanism=$(we_mechanism) || { printf '%s\n' "$mechanism"; exit 1; }
  case $mechanism in
    but) need but ;;
    *)   need wt ;;
  esac
}

# --- create -----------------------------------------------------------------

# Warning a create records when the selected mechanism failed and the fallback
# took over. Empty means "the selected mechanism did it". Read by the caller
# after we_create returns, so this function must not run in a subshell.
# shellcheck disable=SC2034  # read by workspace.sh, invisible from here
WE_CREATE_WARNING=''

# worktrunk adapter: creates the branch when it does not exist yet and checks out
# an existing ref otherwise. --no-cd keeps it from changing directory (a subagent
# shell could not act on a cd); --yes is what makes it headless: project hooks
# (pre-start, post-start) otherwise prompt for approval and fail without a TTY.
# Prints the path, returns 1 when the tool refused and 2 when it named no path.
#
# No `head -n1` on the payload: wt prints --format=json PRETTY-printed, so the
# whole document is what jq has to read (a first line would be a lone brace).
_we_git_create() { # <branch> <base>
  local branch=$1 base=${2:-} out='' rc=0
  if git show-ref --verify --quiet "refs/heads/$branch"; then
    out=$(wt --yes switch "$branch" --no-cd --format=json 2>/dev/null) || rc=$?
  else
    local -a args=(--yes switch --create "$branch" --no-cd --format=json)
    [[ -n $base ]] && args+=(--base "$base")
    out=$(wt "${args[@]}" 2>/dev/null) || rc=$?
  fi
  [[ $rc -eq 0 ]] || return 1
  local path=''
  path=$(printf '%s' "$out" | jq -r '.path // empty' 2>/dev/null) || path=''
  [[ -n $path ]] || return 2
  printf '%s\n' "$path"
}

# GitButler adapter. `but worktree new <name> --json` creates the branch when it
# does not exist and checks out an existing one when it does; -A pins the start
# point, and is passed only for a fresh branch (an existing ref is its own start
# point, and but refuses the flag there). The payload is
#   {"name": ..., "path": ..., "refName": ..., "base": ...}
# and `.path` is the checkout. Prints the path, returns 1 when but refused.
_we_but_create() { # <branch> <base>
  local branch=$1 base=${2:-} out='' rc=0
  local -a args=(worktree new "$branch")
  if ! git show-ref --verify --quiet "refs/heads/$branch" && [[ -n $base ]]; then
    args+=(-A "$base")
  fi
  args+=(--json)
  # No `head -n1` here either: like wt, but prints the payload PRETTY-printed,
  # so the whole document is what jq has to read (a first line would be a brace).
  out=$(but "${args[@]}" 2>/dev/null) || rc=$?
  [[ $rc -eq 0 ]] || return 1
  local path=''
  path=$(printf '%s' "$out" | jq -r '.path // empty' 2>/dev/null) || path=''
  [[ -n $path ]] || return 1
  printf '%s\n' "$path"
}

# Create the working environment for BRANCH cut from BASE (empty BASE = the
# mechanism's own default). Prints the created path on stdout.
#
# A selected mechanism that fails does not fail the run: the git adapter creates
# it instead and WE_CREATE_WARNING says so, because "the run continues" and "the
# caller knows which mechanism ran" are both part of the contract. Only a git
# adapter failure is fatal — there is nothing left to fall back to.
# Status: 0 ok, 1 the tool refused, 2 the tool reported success and named no path.
we_create() { # <branch> <base>
  local branch=$1 base=${2:-} mech='' path='' rc=0
  WE_CREATE_WARNING=''
  mech=$(we_mechanism) || return 1
  if [[ $mech == but ]]; then
    path=$(_we_but_create "$branch" "$base") || rc=$?
    if [[ $rc -eq 0 && -n $path ]]; then
      printf '%s\n' "$path"
      return 0
    fi
    # shellcheck disable=SC2034  # read by workspace.sh, invisible from here
    WE_CREATE_WARNING=worktree_backend_fell_back
  fi
  _we_git_create "$branch" "$base"
}

# --- remove -----------------------------------------------------------------

# worktrunk adapter. wt takes a branch name OR a worktree path, and the path is
# what the seam is given, so nothing here has to re-derive a branch. -f is
# deliberate: the guards in the remove verb have already decided that this
# checkout may go (a dirty one needs --force and a still-unmerged one never gets
# here), and wt never prompts without --foreground anyway, so an unfledged
# second refusal would only turn a decided removal into a failure.
_we_git_remove() { # <path>
  wt --yes remove --no-delete-branch -f "$1" >/dev/null 2>&1
}

# GitButler adapter. -f for the same reason as above; but keeps the branch the
# worktree had checked out, which is what the remove verb's contract requires.
_we_but_remove() { # <path>
  but worktree remove -f "$1" --json >/dev/null 2>&1
}

# Remove the checkout at PATH. Idempotent: the goal state is "that path is not
# there", so a second call succeeds. Non-zero ONLY when the path survives — the
# adapter's own exit status is not the answer, the filesystem is.
we_remove() { # <path>
  local path=$1 mech=''
  [[ -n $path ]] || return 0
  mech=$(we_mechanism) || return 1
  case $mech in
    but) _we_but_remove "$path" || true ;;
    *)   _we_git_remove "$path" || true ;;
  esac
  [[ -e $path ]] && return 1
  return 0
}

# --- lookup -----------------------------------------------------------------

# Path of the checkout holding BRANCH, empty when there is none. Mechanism-
# neutral on purpose: every mechanism swe can select produces a linked checkout,
# so git's own probe answers for all of them and a lookup never has to ask which
# mechanism made it.
we_for_branch() { # <branch>
  working_environment_for_branch "$1"
}

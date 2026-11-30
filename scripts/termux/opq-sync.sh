#!/usr/bin/env bash
# opq-sync — keep the phone's opayque checkout in step with what cloud Claude pushes.
#
# Flow: cloud Claude pushes to a claude/* branch -> GitHub Actions CI runs ->
# this script sees the new green commit, fast-forwards, reinstalls deps if the
# lockfile changed, and (optionally) drops in the CI-built .next.
#
# Usage:
#   opq-sync.sh            one check, then exit
#   opq-sync.sh --watch    keep checking every $OPQ_INTERVAL seconds
#   opq-sync.sh --status   show what would be synced, change nothing
#
# Settings (env vars, or put them in ~/.config/opq-sync.env):
#   OPQ_DIR        repo path on the phone            (default: ~/opayque)
#   OPQ_BRANCH     branch to follow, or "auto" = newest claude/* branch (default: auto)
#   OPQ_INTERVAL   seconds between checks in --watch (default: 300)
#   OPQ_REQUIRE_CI 1 = only take commits whose CI passed (needs gh)  (default: 1)
#   OPQ_CI_BUILD   1 = download CI's .next instead of building      (default: 1)
#   OPQ_LOCAL_BUILD 1 = run `yarn build` on the phone if no CI build (default: 0)
set -uo pipefail

CONF="${HOME}/.config/opq-sync.env"
[ -f "$CONF" ] && . "$CONF"

OPQ_DIR="${OPQ_DIR:-$HOME/opayque}"
OPQ_BRANCH="${OPQ_BRANCH:-auto}"
OPQ_INTERVAL="${OPQ_INTERVAL:-300}"
OPQ_REQUIRE_CI="${OPQ_REQUIRE_CI:-1}"
OPQ_CI_BUILD="${OPQ_CI_BUILD:-1}"
OPQ_LOCAL_BUILD="${OPQ_LOCAL_BUILD:-0}"
LOG="${OPQ_LOG:-$HOME/.cache/opq-sync.log}"
mkdir -p "$(dirname "$LOG")"

log()  { echo "[$(date '+%H:%M:%S')] $*" | tee -a "$LOG"; }
have() { command -v "$1" >/dev/null 2>&1; }

# Phone notification when Termux:API is reachable from proot (optional).
notify() {
  local tn=/data/data/com.termux/files/usr/bin/termux-notification
  if [ -x "$tn" ]; then "$tn" --id opq-sync --title "opayque sync" --content "$*" >/dev/null 2>&1 || true; fi
}

# Run with a timeout and report DONE / STUCK / FAILED (house rule).
run() {
  local n="$1"; shift
  timeout "$n" "$@"; local ec=$?
  if [ $ec -eq 124 ]; then log "STUCK — killed after ${n}s: $*"
  elif [ $ec -ne 0 ]; then log "FAILED (exit $ec): $*"; fi
  return $ec
}

pick_branch() {
  if [ "$OPQ_BRANCH" != "auto" ]; then echo "$OPQ_BRANCH"; return; fi
  git for-each-ref --sort=-committerdate --format='%(refname:lstrip=3)' \
    'refs/remotes/origin/claude/' | head -n1
}

# Prints: success | failure | pending | none | unknown
ci_state() {
  local sha="$1"
  have gh || { echo unknown; return; }
  local out
  out=$(timeout 30 gh run list --commit "$sha" --workflow CI --json status,conclusion \
        -q '.[0] | if . == null then "none" elif .status != "completed" then "pending" else .conclusion end' 2>/dev/null) \
    || { echo unknown; return; }
  echo "${out:-none}"
}

fetch_ci_build() {
  local sha="$1" tmp
  have gh || return 1
  local run_id
  run_id=$(timeout 30 gh run list --commit "$sha" --workflow CI --status success \
           --json databaseId -q '.[0].databaseId' 2>/dev/null)
  [ -n "$run_id" ] || return 1
  tmp=$(mktemp -d)
  if run 300 gh run download "$run_id" -n next-build -D "$tmp"; then
    rm -rf .next.prev; [ -d .next ] && mv .next .next.prev
    mv "$tmp" .next && rm -rf .next.prev
    log "Installed CI build from run $run_id"
    return 0
  fi
  rm -rf "$tmp"; return 1
}

sync_once() {
  cd "$OPQ_DIR" 2>/dev/null || { log "No repo at $OPQ_DIR (set OPQ_DIR)"; return 1; }

  run 120 git fetch --prune origin '+refs/heads/claude/*:refs/remotes/origin/claude/*' \
      '+refs/heads/main:refs/remotes/origin/main' -q || return 1

  local branch; branch=$(pick_branch)
  [ -n "$branch" ] || { log "No claude/* branch on origin yet"; return 0; }

  local remote_sha local_sha current
  remote_sha=$(git rev-parse "origin/$branch")
  current=$(git rev-parse --abbrev-ref HEAD 2>/dev/null)
  local_sha=$(git rev-parse -q --verify HEAD 2>/dev/null)

  if [ "$current" = "$branch" ] && [ "$local_sha" = "$remote_sha" ]; then
    log "Up to date: $branch @ ${remote_sha:0:7}"; return 0
  fi

  local ci; ci=$(ci_state "$remote_sha")
  if [ "$OPQ_REQUIRE_CI" = "1" ] && [ "$ci" != "success" ]; then
    log "Waiting: $branch @ ${remote_sha:0:7} CI=$ci"
    [ "$ci" = "failure" ] && notify "CI failed on $branch @ ${remote_sha:0:7}"
    return 0
  fi

  [ "${STATUS_ONLY:-0}" = "1" ] && { log "Would sync $branch -> ${remote_sha:0:7} (CI=$ci)"; return 0; }

  # Never clobber work done on the phone.
  if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
    log "Local uncommitted changes — skipping. Commit/stash, then rerun."
    notify "Update ready on $branch but local changes block it"
    return 0
  fi

  local old_lock; old_lock=$(git rev-parse -q --verify HEAD:yarn.lock 2>/dev/null)

  # Refuse to drop commits that exist only on the phone.
  local mine
  mine=$(git rev-parse -q --verify "refs/heads/$branch" 2>/dev/null)
  if [ -n "$mine" ] && ! git merge-base --is-ancestor "$mine" "$remote_sha"; then
    if git merge-base --is-ancestor "$remote_sha" "$mine"; then
      log "Phone is ahead on $branch — push your commits (git push). Nothing to pull."
    else
      log "$branch diverged (phone and cloud both committed). Merge/rebase by hand; skipping."
      notify "Sync blocked: $branch diverged"
    fi
    return 0
  fi

  if [ "$current" != "$branch" ]; then
    run 60 git checkout -q -B "$branch" "origin/$branch" || return 1
  else
    run 60 git merge --ff-only -q "origin/$branch" || return 1
  fi
  log "Updated to $branch @ ${remote_sha:0:7}"

  if [ "$(git rev-parse -q --verify HEAD:yarn.lock)" != "$old_lock" ] || [ ! -d node_modules ]; then
    log "Dependencies changed — installing"
    run 600 yarn install --frozen-lockfile --network-timeout 600000 || { notify "yarn install failed"; return 1; }
  fi

  local built=0
  if [ "$OPQ_CI_BUILD" = "1" ] && fetch_ci_build "$remote_sha"; then built=1; fi
  if [ $built -eq 0 ] && [ "$OPQ_LOCAL_BUILD" = "1" ]; then
    log "Building locally"; run 900 yarn build && built=1
  fi

  notify "Synced $branch @ ${remote_sha:0:7}$([ $built -eq 1 ] && echo ' (build ready)')"
  log "DONE"
}

case "${1:-}" in
  --watch)  log "Watching every ${OPQ_INTERVAL}s (Ctrl-C to stop)"
            while true; do sync_once; sleep "$OPQ_INTERVAL"; done ;;
  --status) STATUS_ONLY=1 sync_once ;;
  ""|--once) sync_once ;;
  *) sed -n '2,20p' "$0"; exit 2 ;;
esac

#!/usr/bin/env bash
# One-time setup of opq-sync inside proot Debian on the phone.
# Safe to rerun. Backs up ~/.bashrc, adds single lines only, checks syntax.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"

echo "Repo: $REPO"
command -v git  >/dev/null || { echo "Install git:  apt install -y git"; exit 1; }
command -v yarn >/dev/null || echo "NOTE: yarn missing — npm i -g yarn"
command -v gh   >/dev/null || echo "NOTE: gh missing — CI check + CI build download need it: apt install -y gh && gh auth login"

mkdir -p "$HOME/.config"
CONF="$HOME/.config/opq-sync.env"
if [ ! -f "$CONF" ]; then
  cat > "$CONF" <<EOF
OPQ_DIR="$REPO"
OPQ_BRANCH=auto
OPQ_INTERVAL=300
OPQ_REQUIRE_CI=1
OPQ_CI_BUILD=1
OPQ_LOCAL_BUILD=0
EOF
  echo "Wrote $CONF"
fi

chmod +x "$HERE/opq-sync.sh"

RC="$HOME/.bashrc"
add_line() { grep -qxF "$1" "$RC" 2>/dev/null || echo "$1" >> "$RC"; }
cp "$RC" "$RC.bak.$(date +%s)" 2>/dev/null || touch "$RC"
add_line "alias opqsync='bash $HERE/opq-sync.sh'"
add_line "alias opqwatch='bash $HERE/opq-sync.sh --watch'"
add_line "alias opqlog='tail -n 25 \$HOME/.cache/opq-sync.log'"
bash -n "$RC" && echo "~/.bashrc OK — run: source ~/.bashrc"

echo
echo "Next:"
echo "  opqsync --status   # see what's waiting"
echo "  opqsync            # sync once"
echo "  opqwatch           # keep syncing every 5 min"

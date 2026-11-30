# Cloud Claude → phone sync

Cloud Claude pushes to a `claude/*` branch. CI runs on it, and your phone pulls it automatically once CI passes.

```
cloud Claude ──push──▶ GitHub claude/* ──▶ CI (typecheck, lint, tests, build)
                                              │ green + .next artifact
phone (proot Debian) ◀── opq-sync ────────────┘  pull, yarn install, drop in build
```

## One-time setup (proot Debian)

```bash
apt install -y git gh && npm i -g yarn
gh auth login                      # GitHub.com → HTTPS → paste the code in Chrome
git clone git@github.com:Timothymycompc/opayque.git ~/opayque   # skip if already cloned
bash ~/opayque/scripts/termux/install.sh && source ~/.bashrc
```

## Daily use

| Command | What it does |
|---|---|
| `opqsync --status` | Show the newest cloud branch and its CI state. Changes nothing. |
| `opqsync` | Sync once. |
| `opqwatch` | Check every 5 minutes. Leave it running in a Termux session. |
| `opqlog` | Show the last 25 log lines. |

Settings are in `~/.config/opq-sync.env`:
- `OPQ_BRANCH=auto` follows the newest `claude/*` branch. Set it to a branch name to pin one.
- `OPQ_REQUIRE_CI=0` pulls without waiting for CI.
- `OPQ_LOCAL_BUILD=1` builds on the phone when no CI build is available.

## Safety

The script never overwrites work on the phone. It skips the sync and tells you why when:
- the phone has uncommitted changes
- the phone has commits that aren't pushed yet
- the phone and the cloud both committed to the same branch

## The CI build (`.next`)

CI uploads its `.next` build so the phone can skip `next build`, which is heavy on phone RAM. The CI build only knows the public `NEXT_PUBLIC_*` values that are set as **repo Actions variables** (Settings → Secrets and variables → Actions → Variables). Until those are set, either use the build only for smoke tests, or set `OPQ_CI_BUILD=0 OPQ_LOCAL_BUILD=1`. Keep real secrets out of variables.

## Phone notifications

If the Termux:API app is installed and you've run `pkg install termux-api` on the Termux side, you get a notification each time a sync finishes or gets blocked.

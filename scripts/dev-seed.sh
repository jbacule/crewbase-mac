#!/bin/zsh
# Copies the stable Crewbase data into Crewbase Dev, without secrets, so Dev starts with realistic data.
#
#   scripts/dev-seed.sh            # refuses if Dev already has data
#   scripts/dev-seed.sh --force    # replaces Dev's data (the old copy is kept as a backup)
#   scripts/dev-seed.sh --instance <name> [--force]   # seeds the Dev build of worktree <name> instead
#                                  # (~/Library/Application Support/Crewbase Dev Instances/<name>)
#
# What's copied: agents, spaces, channels, memories, chats, skills, routines and settings (a consistent
# SQLite backup, safe while stable Crewbase is running), plus the agent folders in ~/Crewbase.
# What's left out or reset in Dev:
#   - App connections (Gmail, Slack, Jira, GitHub…): rows removed. Their tokens live in stable's Keychain
#     service, which Dev never reads, so Dev can't act on your real accounts until you connect test ones.
#   - Paired phones: removed. Dev uses the dev relay (crewbase-relay-dev) and makes its own pairing identity.
#   - Global shortcuts: cleared, so Dev doesn't fight stable for the same keys.
# Shared, not copied: Claude/Codex CLI account folders. Dev's account rows keep pointing at stable's
# folders (so Dev agents run with your existing sign-ins); Dev can't delete them, since it only removes
# folders inside its own Application Support folder.
set -euo pipefail

DEV_RELAY="https://crewbase-relay-dev.jbacule.workers.dev"
SUPPORT="$HOME/Library/Application Support"
SRC="$SUPPORT/Crewbase"
force=0
instance=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --force) force=1 ;;
        --instance) instance="${2:-}"; shift ;;
        *) echo "Unknown option: $1" >&2; exit 1 ;;
    esac
    shift
done

# Same rules as AppInstance.sanitized and Xcode's rfc1034identifier: lowercase, letters, digits, hyphens.
if [[ -n "$instance" ]]; then
    instance=$(print -r -- "$instance" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9-]+/-/g; s/-+/-/g; s/^-//; s/-$//' | cut -c1-60)
    [[ -n "$instance" ]] || { echo "Give --instance a worktree name." >&2; exit 1; }
    DST="$SUPPORT/Crewbase Dev Instances/$instance"
    DST_WS="$HOME/Crewbase Dev Instances/$instance"
    APP_NAME="Crewbase Dev ($instance)"
else
    DST="$SUPPORT/Crewbase Dev"
    DST_WS="$HOME/Crewbase Dev"
    APP_NAME="Crewbase Dev"
fi

# The running app keeps its database open; other Dev instances use other files and may keep running.
if [[ -f "$DST/crewbase.sqlite" ]] && lsof -t "$DST/crewbase.sqlite" >/dev/null 2>&1; then
    echo "Quit $APP_NAME first." >&2
    exit 1
fi
if [[ ! -f "$SRC/crewbase.sqlite" ]]; then
    echo "No stable data at $SRC." >&2
    exit 1
fi
if [[ -f "$DST/crewbase.sqlite" && $force -eq 0 ]]; then
    echo "$APP_NAME already has data. Run with --force to replace it (the old copy is kept)." >&2
    exit 1
fi

stamp=$(date +%Y%m%d-%H%M%S)
if [[ -d "$DST" ]]; then
    mv "$DST" "$DST.before-seed-$stamp"
    echo "Kept the old Dev data at: $DST.before-seed-$stamp"
fi
if [[ -d "$DST_WS" ]]; then
    mv "$DST_WS" "$DST_WS.before-seed-$stamp"
    echo "Kept the old Dev folders at: $DST_WS.before-seed-$stamp"
fi

mkdir -p "$DST"
chmod 700 "$DST"
sqlite3 "$SRC/crewbase.sqlite" ".backup '$DST/crewbase.sqlite'"
chmod 600 "$DST/crewbase.sqlite"

# Agent folders (CLAUDE.md, notes, files the agents keep).
if [[ -d "$SRC_WS" ]]; then
    rsync -a "$SRC_WS/" "$DST_WS/"
fi

sqlite3 "$DST/crewbase.sqlite" <<SQL
PRAGMA foreign_keys = ON;
BEGIN;
DELETE FROM appConnection;
DELETE FROM setting WHERE key IN ('mobileDevices', 'globalShortcuts', 'lastWorkspace');
DELETE FROM setting WHERE key LIKE 'activeBackup.%';
UPDATE setting SET value = json_set(value, '$.relayURL', '$DEV_RELAY') WHERE key = 'mobile';
UPDATE agent SET workspaceDir = replace(workspaceDir, '$SRC_WS/', '$DST_WS/') WHERE workspaceDir LIKE '$SRC_WS/%';
COMMIT;
SQL

agents=$(sqlite3 "$DST/crewbase.sqlite" "select count(*) from agent")
left=$(sqlite3 "$DST/crewbase.sqlite" "select count(*) from agent where workspaceDir like '$SRC_WS/%'")
echo "$APP_NAME seeded from stable: $agents agents, app connections removed, relay set to $DEV_RELAY."
if [[ "$left" != "0" ]]; then
    echo "Note: $left agent folder(s) still point at $SRC_WS." >&2
fi

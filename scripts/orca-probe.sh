#!/usr/bin/env bash
# Validate the TeleOrca path: SSH key auth -> Orca CLI -> running Orca.
# Usage: scripts/orca-probe.sh user@mac   (or "local" to skip SSH)
set -u
TARGET="${1:?usage: orca-probe.sh user@mac | local}"
ORCA="/Applications/Orca.app/Contents/Resources/bin/orca"
run() {
  if [ "$TARGET" = local ]; then env -i HOME="$HOME" PATH=/usr/bin:/bin sh -c "$1"
  else ssh -o BatchMode=yes "$TARGET" "$1"; fi
}
step() { printf '%-28s' "$1"; }

step "SSH (key auth)"
run "true" >/dev/null 2>&1 && echo ok || { echo "FAIL: enable Remote Login and add your key"; exit 1; }
step "Orca CLI present"
run "test -x '$ORCA'" && echo ok || { echo "FAIL: $ORCA not found"; exit 1; }
step "Orca running"
run "'$ORCA' status --json || true" | grep -q '"reachable": true' && echo ok || { echo "FAIL: open Orca on the Mac"; exit 1; }
step "worktree ps"
run "'$ORCA' worktree ps --json || true" | grep -q '"ok": true' && echo ok || echo FAIL
step "terminal list"
run "'$ORCA' terminal list --json || true" | grep -q '"ok": true' && echo ok || echo FAIL
step "agent list"
run "'$ORCA' agent list --json || true" | grep -q '"ok": true' && echo ok || echo FAIL

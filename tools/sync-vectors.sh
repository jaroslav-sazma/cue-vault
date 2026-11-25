#!/usr/bin/env bash
# Copies the canonical vault vectors, the launcher's fixtures/vault/*.json and *.cuevault, into
# fixtures/vault/, removing vectors the launcher no longer has; the launcher's README there is not
# copied. A launcher checkout without fixtures/vault/ (one from before the vault) leaves this repo's
# vectors as they are. The launcher defaults to the sibling checkout that the tests' parity check
# compares against; pass another path as the only argument.
#
#   tools/sync-vectors.sh [launcher-repo]
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
launcher=${1:-$root/../../Android/Launcher}

if [ -d "$launcher/fixtures/vault" ]; then
  mkdir -p "$root/fixtures/vault"
  rsync -a --delete --exclude '.*' --include '*.json' --include '*.cuevault' --exclude '*' \
    "$launcher/fixtures/vault/" "$root/fixtures/vault/"
else
  echo "no vault vectors at $launcher/fixtures/vault; fixtures/vault/ left as it is" >&2
fi
git -C "$root" status --short -- fixtures/vault

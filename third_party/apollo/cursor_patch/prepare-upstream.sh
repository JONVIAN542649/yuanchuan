#!/usr/bin/env bash
# Prepare a clean, isolated Apollo worktree. This never starts or installs Apollo.
set -euo pipefail
test "$#" -eq 1 || { echo 'Usage: prepare-upstream.sh /path/to/clean-apollo-checkout' >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
upstream=$(cd "$1" && pwd)
test "$(git -C "$upstream" rev-parse HEAD)" = 0cd32abaaa141d262477d039ac447b38fe99c394 ||
  { echo 'Wrong Apollo commit; expected the v0.4.6 source used by 原传' >&2; exit 2; }
test -z "$(git -C "$upstream" status --porcelain)" ||
  { echo 'Apollo checkout is not clean; use an isolated worktree' >&2; exit 2; }
git -C "$upstream" apply --check "$here/apollo-v0.4.6-stream-cursor.patch" "$here/apollo-openssl-compat.patch"
test ! -e "$upstream/src/cursor_style.h" && test ! -e "$upstream/src/cursor_style_state.h"
git -C "$upstream" apply "$here/apollo-v0.4.6-stream-cursor.patch" "$here/apollo-openssl-compat.patch"
cp "$here/cursor_style.h" "$here/cursor_style_state.h" "$upstream/src/"
# Apollo v0.4.6 overrides command-line -D values with a normal variable.
# Compile out run_tray, end_tray and all session notification updates.
constants="$upstream/cmake/prep/constants.cmake"
grep -Eq '^set\(SUNSHINE_TRAY 1\)[[:space:]]*$' "$constants"
sed -i 's/^set(SUNSHINE_TRAY 1)/set(SUNSHINE_TRAY 0)/' "$constants"

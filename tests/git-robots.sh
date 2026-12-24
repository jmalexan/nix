#!/usr/bin/env bash
# Run with the built git-robots on PATH. Substitute only the SSH transport.
set -euo pipefail
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export HOME=$scratch GIT_CONFIG_NOSYSTEM=1 GIT_SSH_VARIANT=ssh
export GIT_SSH_COMMAND="$scratch/ssh" SOURCE="$scratch/source"
cat > "$scratch/ssh" <<'SSH'
#!/bin/sh
if [ "$1" = -o ]; then shift 2; fi
test "$1" = robot@robots || exit 1
test "$2" = "git-upload-pack '/home/robot/dev/demo'" || exit 1
exec git-upload-pack "$SOURCE"
SSH
chmod +x "$scratch/ssh"
git config --global user.name Tester
git config --global user.email test@example.org
git init -q -b main "$SOURCE"
git -C "$SOURCE" commit -qm base --allow-empty
git clone -q "$SOURCE" "$scratch/demo"
cd "$scratch/demo"
git -C "$SOURCE" switch -qc robot/example
git -C "$SOURCE" commit -qm first --allow-empty
git robots | grep '^robot/example '
test "$(git branch --show-current)" = main
test "$(git remote get-url --push robots)" = file:///dev/null
touch untracked
if git robots example; then exit 1; fi
rm untracked
git robots example
test "$(git rev-parse HEAD)" = "$(git -C "$SOURCE" rev-parse HEAD)"
git -C "$SOURCE" commit -qm second --allow-empty
git robots robot/example
test "$(git rev-parse HEAD)" = "$(git -C "$SOURCE" rev-parse HEAD)"
git commit -qm local --allow-empty
git switch main
if git robots example; then exit 1; fi
test "$(git branch --show-current)" = main
git -C "$SOURCE" switch main
git -C "$SOURCE" branch -D robot/example
test -z "$(git robots)"
git remote set-url robots file:///dev/null
if git robots; then exit 1; fi

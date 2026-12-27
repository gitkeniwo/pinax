#!/bin/bash
# CI only: fetches the sources of pinax-sync and builds and signs the tool to
# publish, into <out-dir>/pinax-sync. It hides what the build prints and says
# only which step failed.
#
#     Scripts/ci-build-sync.sh <out-dir>
#
# Environment:
#   PINAX_SYNC_REPO        owner/name of the repository.
#   PINAX_SYNC_DEPLOY_KEY  private half of a read-only deploy key for it.
#   PINAX_SYNC_REF         branch, tag or full commit hash. Default main.
#   PINAX_SIGN_IDENTITY, PINAX_SIGN_KEYCHAIN
#                          as Scripts/ci-import-cert.sh sets them.

set -euo pipefail

fail() { echo "error: $*" >&2; exit 1; }
# Runs a command without a word of its output.
quietly() { "$@" >/dev/null 2>&1; }

[ $# -eq 1 ] || { echo "usage: Scripts/ci-build-sync.sh <out-dir>" >&2; exit 64; }
[ -n "${PINAX_SYNC_REPO:-}" ] || fail "PINAX_SYNC_REPO is not set"
[ -n "${PINAX_SYNC_DEPLOY_KEY:-}" ] || fail "PINAX_SYNC_DEPLOY_KEY is not set"
[ -n "${PINAX_SIGN_IDENTITY:-}" ] || fail "there is no signing identity"
REF="${PINAX_SYNC_REF:-main}"
[[ "$REF" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] || fail "the ref for pinax-sync is not usable"

mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
WORK="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/sync-build.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
trap 'exit 1' INT TERM

# The key is a file for as long as the fetch takes, and never in a git config.
URL="git@github.com:$PINAX_SYNC_REPO.git"
(umask 077 && printf '%s\n' "$PINAX_SYNC_DEPLOY_KEY" > "$WORK/key")
# GitHub's host key, from https://api.github.com/meta.
echo "github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl" > "$WORK/known_hosts"
# The build needs none of these.
unset PINAX_SYNC_DEPLOY_KEY PINAX_SYNC_REPO GH_TOKEN GITHUB_TOKEN

echo "Fetching the sources of pinax-sync"
SSH="ssh -F /dev/null -i '$WORK/key' -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile='$WORK/known_hosts'"
quietly git init "$WORK/source" || fail "could not prepare a folder for pinax-sync"
# All of the history: the build number is the number of commits.
quietly env GIT_SSH_COMMAND="$SSH" git -C "$WORK/source" fetch --no-tags "$URL" "$REF" \
  || fail "could not fetch the sources of pinax-sync; check the deploy key, the repository and the ref"
rm -f "$WORK/key"
quietly git -C "$WORK/source" checkout --detach FETCH_HEAD || fail "could not check out pinax-sync"

echo "Building pinax-sync"
quietly "$WORK/source/Scripts/build-sync.sh" --release "$OUT" \
  || fail "pinax-sync did not build; its output is not shown here, so build the same commit locally"
[ -x "$OUT/pinax-sync" ] || fail "the build left no pinax-sync"
echo "Built pinax-sync"

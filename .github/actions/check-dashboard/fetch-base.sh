#!/usr/bin/env bash
set -euo pipefail

since=$1
if [[ ! "$since" =~ ^[0-9a-f]{40}$ ]]; then
  echo "Use a full lowercase commit SHA for the dashboard comparison" >&2
  exit 1
fi
git fetch -q --no-tags --depth=1 origin "$since"
if [[ "$(git rev-parse --verify 'FETCH_HEAD^{commit}')" != "$since" ]]; then
  echo "The fetched object does not identify the requested commit" >&2
  exit 1
fi

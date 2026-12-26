#!/usr/bin/env bash
# Usage: ./scripts/bump-version.sh 0.2.0

set -euo pipefail

NEW_VERSION="${1:-}"
if [ -z "$NEW_VERSION" ]; then
  echo "Usage: $0 <new-version>" >&2
  echo "Example: $0 0.2.0" >&2
  exit 1
fi

if ! [[ "$NEW_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Error: version must be SemVer (x.y.z)" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
# The release body uses the UTC committer date of the candidate.
TODAY="$(date -u +%Y-%m-%d)"

# Cross-platform sed -i: macOS uses sed -i '', GNU uses sed -i
sedi() {
  if grep -q GNU <<<"$(sed --version 2>/dev/null)"; then
    sed -i "$@"
  else
    sed -i '' "$@"
  fi
}

echo "Bumping release version to $NEW_VERSION"

# A malformed changelog fragment stops the bump before any file changes.
python3 "$ROOT_DIR/scripts/changelog-fragments.py" check --dir "$ROOT_DIR/changelog.d"

# A fragment whose entries are already in CHANGELOG.md would duplicate them if
# assembled again. Refuse with exit 3 while any remain so the release author can
# clean them up with `changelog-fragments.py folded --delete`.
folded_err="$(mktemp)"
folded_out="$(mktemp)"
folded_status=0
python3 "$ROOT_DIR/scripts/changelog-fragments.py" folded \
  --dir "$ROOT_DIR/changelog.d" --changelog "$ROOT_DIR/CHANGELOG.md" --strict \
  >"$folded_out" 2>"$folded_err" || folded_status=$?
if [ "$folded_status" -eq 3 ]; then
  cat "$folded_out" >&2
  echo "error: fragments above are already folded into CHANGELOG.md; run" \
    "scripts/changelog-fragments.py folded --delete (or delete them by" \
    "hand) and rerun. If one is a new entry that repeats an old sentence," \
    "reword it instead of deleting it." >&2
  rm -f "$folded_err" "$folded_out"
  exit 1
fi
if [ "$folded_status" -ne 0 ]; then
  # A crash must not look like an empty list.
  echo "warning: folded-fragment report failed (exit $folded_status)" >&2
  sed 's/^/  /' "$folded_err" >&2
elif [ -s "$folded_out" ]; then
  cat "$folded_out" >&2
fi
rm -f "$folded_err" "$folded_out"


# 1) The version lives in dune-project; everything below follows it.
sedi -E "s/^\(version [^)]+\)$/\(version $NEW_VERSION\)/" \
  "$ROOT_DIR/dune-project"
echo "  dune-project updated"

# 2) masc.opam is generated from dune-project. The bump writes the same line
# dune would; scripts/check-opam-file-regenerated.sh compares it with dune.
if [ -f "$ROOT_DIR/masc.opam" ]; then
  sedi -E "s/^version: \"[^\"]*\"$/version: \"$NEW_VERSION\"/" "$ROOT_DIR/masc.opam"
  echo "  masc.opam version synchronized (CI verifies generated metadata)"
fi

# 3) CHANGELOG: make sure the [NEW_VERSION] section exists, then fold any
# optional fragments in changelog.d/ — and anything still sitting in
# [Unreleased] — straight into it.
if ! grep -q "^## \[$NEW_VERSION\]" "$ROOT_DIR/CHANGELOG.md"; then
  tmp_file="$(mktemp)"
  # The stub goes under [Unreleased], above the newest release, so
  # [Unreleased] stays the first section changelog-fragments.py reads. It
  # names the section and date only: assemble --into fills in the sections
  # the fragments bring.
  awk -v ver="$NEW_VERSION" -v d="$TODAY" '
    !done && /^## \[[0-9]/ {
      print "## [" ver "] - " d;
      print "";
      done = 1
    }
    { print }
  ' "$ROOT_DIR/CHANGELOG.md" > "$tmp_file"
  mv "$tmp_file" "$ROOT_DIR/CHANGELOG.md"
  echo "  CHANGELOG.md section added"
else
  echo "  CHANGELOG already has $NEW_VERSION entry"
fi
python3 "$ROOT_DIR/scripts/changelog-fragments.py" assemble \
  --dir "$ROOT_DIR/changelog.d" --changelog "$ROOT_DIR/CHANGELOG.md" \
  --into "$NEW_VERSION"

echo ""
echo "Release version layers:"
echo "  1) release SemVer: $NEW_VERSION"
echo "  2) protocol matrix: see /health.protocol + mcp-protocol-version"
echo "  3) artifact schema: report/proof JSON schema_version"
echo "  4) pre-1.0 lane: use 0.y.0 for promise trains, 0.y.z for stabilization"
echo ""
echo "Next:"
echo "  scripts/check-version-truth.sh"
echo "  # Build and installed-release smoke run in CI."
echo "  git add dune-project CHANGELOG.md changelog.d masc.opam"
echo "  git commit -m \"chore(release): bump version to $NEW_VERSION\""

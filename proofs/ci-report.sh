#!/usr/bin/env bash
# Stage the artifacts from one verification run in its private directory.
# The workflow uploads the ordinary receipt only after this step succeeds.
set -euo pipefail
mode=$1 status=$2 out=$3
raw="$out/run.tmp"

case "$mode" in
  --json)
    [[ "$status" == 0 ]] || exit "$status"
    receipt=$raw
    ;;
  --composition)
    # An uncovered suite produces a useful report and a failing exit.
    # A compiler failure leaves no report. Preserve that failure as well.
    if [[ "$status" != 0 && ! -s "$raw" ]]; then exit "$status"; fi
    receipt="$out/verification.tmp"
    jq -ces --argjson status "$status" '
      select(length == 1) | .[0] |
      select(.schema == "masc.rocq.composition.v2" and
             (.uncovered | type == "array") and
             ((.uncovered == []) == ($status == 0))) | .verification
    ' "$raw" >"$receipt"
    ;;
  *) exit 2 ;;
esac

jq -esf "$(dirname "$0")/ci-report.jq" "$receipt" >/dev/null
if [[ "$mode" == --composition ]]; then
  mv "$raw" "$out/composition.json"
  echo "composition=true"
fi
[[ "$status" == 0 ]] || exit "$status"
mv "$receipt" "$out/verified.json"

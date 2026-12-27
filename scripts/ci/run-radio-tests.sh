#!/usr/bin/env bash
# Run each test in its own interpreter so imports cannot leak between files.
set -euo pipefail
case "$1" in
  web|programs) ;;
  *) echo "expected web or programs" >&2; exit 2 ;;
esac
python="$2"
paths=$(jq -er --arg group "$1" '.[$group][]' scripts/ci/radio-pr.json)
while IFS= read -r path; do
  if [[ "$path" == addons/tests/test_radio_web.py ]]; then
    "$python" -I scripts/ci/run_tests_without_skips.py "$path" \
      --allow-skip MultiChannelWebReceiverTests.test_commercial_spot_uses_expressive_voice_jingle_and_ducked_bgm </dev/null
  else
    "$python" -I scripts/ci/run_tests_without_skips.py "$path" </dev/null
  fi
done <<< "$paths"
if [[ "$1" == programs ]]; then
  for path in addons/tests/test_radio_*_in_ocaml.py; do
    "$python" -I scripts/ci/run_tests_without_skips.py "$path"
  done
fi

#!/bin/bash
# Whether the test of a page at several widths tells the engine before the change (run/old) from this one.
set -u
mkdir -p run/old/test
cp test/widths.test.ts test/program.ts run/old/test/ && (cd run/old && node --test --test-timeout=120000 test/widths.test.ts); echo "REMEMBERED before the change: exit $?"
node --test --test-timeout=120000 test/widths.test.ts; echo "REMEMBERED after the change: exit $?"

#!/bin/bash
# Whether an engine passes the new test about fonts. The one as it was should not.
node --test --test-name-pattern 'fonts are told' test/between.test.ts 2>&1 | head -60

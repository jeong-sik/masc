#!/bin/bash
# Whether the engine as it was fails the new test about fonts. It should.
node --test --test-name-pattern 'fonts are told' test/between.test.ts 2>&1 | head -60

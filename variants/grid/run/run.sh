#!/bin/bash
# Three parts in a grid. Before the parts were put into the page ahead of the browser this has to fail, and from then on to hold.
set -u
node --test --test-timeout=300000 --test-name-pattern 'parts that stand in a grid' test/serve.test.ts 2>&1 | tee "$1/grid.txt"; exit "${PIPESTATUS[0]}"

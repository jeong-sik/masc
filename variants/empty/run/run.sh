#!/bin/bash
# What this run is asked for beside the tests: a picture that came and of which a browser draws nothing has to be told, and one that is drawn must not be.
set -u
node run/empty.ts 2>&1 | tee "$1/empty.txt"
exit "${PIPESTATUS[0]}"

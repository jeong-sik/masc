#!/bin/bash
# Draws lists of fonts as a foundation has them, without quotes and with them, and lists that begin with the font of
# the system. The first argument is where results go. It ends with 1 when the two ways of writing drew two pictures.
set -u
node run/lists.ts "$1" 2>&1 | tee "$1/lists.txt"
exit "${PIPESTATUS[0]}"

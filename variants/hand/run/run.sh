#!/bin/bash
# What a page looks like once a person changed it, and what the engine then says of it.
set -euo pipefail
OUT="$1" node --test --test-timeout=300000 run/hand.eyes.ts
ls -la "$1"

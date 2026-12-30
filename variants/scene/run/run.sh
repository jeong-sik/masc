#!/bin/bash
# Reads the example pages as trees, lays each out again from its tree alone, and holds the boxes against each other.
set -euo pipefail
node run/scene.eyes.ts "$1"

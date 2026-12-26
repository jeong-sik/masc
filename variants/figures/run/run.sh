#!/bin/bash
# On macOS nothing is told of a bar over a word in a line of figures that are all as wide. What does the engine read there?
set -u
node run/figures.mjs "$1" | tee "$1/figures.txt"

#!/bin/bash
set -u
perl -e 'alarm shift; exec @ARGV or die "$!"' 300 node run/pairs.ts "$1"

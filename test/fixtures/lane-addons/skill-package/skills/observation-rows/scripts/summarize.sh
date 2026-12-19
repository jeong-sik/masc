#!/bin/sh
# Prints the id and lane of each row in a rows/coverage JSON document on stdin.
jq -r '.rows[] | [.id, .lane_id] | @tsv'

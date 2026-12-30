#!/usr/bin/env bash
# Get Excel files that people made for Apache POI's own tests: pivot tables,
# macros, a sheet that is one chart, files put inside a sheet.
#
#   scripts/harness/excel/public_files.sh <folder>
set -euo pipefail

from="https://raw.githubusercontent.com/apache/poi/03550aa15dccae910fde11a45585cf3112892c58/test-data/spreadsheet"
mkdir -p "$1"
cd "$1"
while read -r sum name; do
  curl -sfL --retry 3 -o "$name" "$from/$name"
  echo "$sum  $name" | shasum -a 256 -c -
done <<'FILES'
8dfa997a642c00a1da8c0750c371f204553a98c537ca046028b052f9b424a074 ConditionalFormattingSamples.xlsx
ea5706d9afc031a8c2afef880559483bad30ab2c18e2857aca5f3cfaa74decf4 DataValidationEvaluations.xlsx
f0ef1d61c9f3d8b27b18a876b8e24676314c6450ed64a725a7bfaa603fdd67e3 ExcelPivotTableSample.xlsx
34779a3208c1625d22058ae1f9dbe5afbde9c815785b77b1d883b4ef03ff42ee ExcelWithAttachments.xlsm
a14e6d478004720480cb99844fd6b00260c804bfa02b3da3f496e2c1fb5c8949 GroupTest.xlsx
930049ddea88c58fbef66620fcba333790aed8da9a003ab209da6955fee1f5c2 link-external-workbook-a.xlsx
f76c986f4ebc25c2cc57c088b2511a1269f4bd61d6223a2ab58db351da348ba6 SimpleMacro.xlsm
792b9f21afdb6b8b1f82345864ee15d55c17a1b54d71c250e82c87304385d362 WithChartSheet.xlsx
629b69bd250d9b4e173eb2088eb80b656b7748b0287cd7b0df0c2dc22c6af7b0 WithThreeCharts.xlsx
FILES

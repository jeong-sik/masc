#!/usr/bin/env bash
# Open each workbook of a folder in ONLYOFFICE's editor, change one cell that
# nothing refers to, and save it to another folder. The editor runs without its
# screens and without a network.
#
#   scripts/harness/excel/onlyoffice.sh <folder of .xlsx> <folder to save to>
set -euo pipefail

image="onlyoffice/documentserver:10.0.0.1@sha256:ca17889f10b11141cc6441836aebdd2835cf3e1b49681b2fd6e155c94b7850b3"
source=$(cd "$1" && pwd)
mkdir -p "$2"
saved=$(cd "$2" && pwd)

docker run --rm --network none --memory 4g --entrypoint bash \
  -v "$source:/source:ro" -v "$saved:/saved" "$image" -euo pipefail -c '
    # The editor measures text with a list of fonts that the image makes when it first starts.
    documentserver-generate-allfonts true > /tmp/fonts.log 2>&1 || { cat /tmp/fonts.log >&2; exit 1; }
    for workbook in /source/*.xlsx; do
      name=$(basename "$workbook")
      cat > /tmp/edit.docbuilder <<SCRIPT
builder.OpenFile("$workbook");
Api.GetActiveSheet().GetRange("Z1").SetValue("1");
builder.SaveFile("xlsx", "/saved/$name");
builder.CloseFile();
SCRIPT
      /var/www/onlyoffice/documentserver/server/FileConverter/bin/docbuilder /tmp/edit.docbuilder
      test -s "/saved/$name" || { echo "$name was not saved" >&2; exit 1; }
    done'

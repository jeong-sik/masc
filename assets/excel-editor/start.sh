#!/usr/bin/env bash
# Starts ONLYOFFICE Docs with its list of fonts already made. The image ships
# without the list, and its own start opens the server first, makes the list,
# and then restarts the server under whoever is editing by then.
set -euo pipefail

documentserver-generate-allfonts true # true: no server runs yet that has to restart
export GENERATE_FONTS=false
exec /app/ds/run-document-server.sh

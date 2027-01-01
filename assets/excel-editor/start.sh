#!/usr/bin/env bash
# Starts ONLYOFFICE Docs with its list of fonts already made. The image ships
# without the list, and its own start opens the server first, makes the list,
# and then restarts the server under whoever is editing by then.
set -euo pipefail

# With this folder the container has no network: masc opens masc.sock in it, and
# the editor's web server opens editor.sock.
sockets=/run/masc
if [[ -d $sockets ]]; then
  ours=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
  cp "$ours/masc.html" /var/www/onlyoffice/documentserver/web-apps/apps/api/documents/
  cp "$ours/local-production-linux.json" /etc/onlyoffice/documentserver/
  cp "$ours/sockets.conf" /etc/nginx/conf.d/masc.conf
  grep -q ' masc\.internal$' /etc/hosts || echo '127.0.0.1 masc.internal' >> /etc/hosts
  rm -f "$sockets/editor.sock" # one left by a stop: nginx does not open over it
fi

# A container keeps /run when it stops. The image does not start its service
# manager while the number in an old pid file belongs to any program, and then
# there is no editor.
rm -f /run/*.pid

documentserver-generate-allfonts true # true: no server runs yet that has to restart
export GENERATE_FONTS=false
exec /app/ds/run-document-server.sh

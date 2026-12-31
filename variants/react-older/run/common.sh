set -uo pipefail
out="$1"; mkdir -p "$out"
# What watches the time must not hold the pipe that a command writes to: whoever reads that would wait for the whole time.
within() { local most="$1"; shift; "$@" & local it=$!; ( sleep "$most"; kill -9 "$it" 2>/dev/null && echo "$(date +%T) stopped after ${most}s: $*" >> "$out/steps.txt" ) > /dev/null 2>&1 & local dog=$!; wait "$it"; local how=$?; kill "$dog" 2>/dev/null; return $how; }
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
made() {
  within 240 node --test run/release.ts > "$out/released.txt" 2>&1; log "released: $?"
  [ -f /tmp/released/slow-bread/release.json ] || { log "no design to follow"; tail -40 "$out/released.txt"; exit 1; }
  cp /tmp/released/was.390.webp "$out/"; cp /tmp/released/slow-bread/DESIGN.md "$out/"
  node -e 'console.log(JSON.stringify(JSON.parse(require("fs").readFileSync("/tmp/released/slow-bread/release.json", "utf8")).begin, null, 1))' > "$out/begin.json"
  grep "^lost" "$out/released.txt"
}
follow() { local as="$1${SITE:+.$SITE}${3:+.bare}"; node run/follow.mjs "$@" > "$out/$as.followed.txt" 2>&1; local how=$?; log "followed for $as: $how"; [ $how = 0 ] || tail -15 "$out/$as.followed.txt"; return $how; }
look() { within 90 npx --yes playwright@latest screenshot --channel=chrome --viewport-size=390,844 --wait-for-timeout="${3:-1500}" "$1" "$out/$2.png" > "$out/$2.look.txt" 2>&1; log "picture of $2: $?"; }

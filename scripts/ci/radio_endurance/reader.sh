set -euo pipefail
umask 077
export DISPLAY
export NO_AT_BRIDGE=0
export GTK_MODULES=gail:atk-bridge
export ACCESSIBILITY_ENABLED=1
export QT_ACCESSIBILITY=1
mkdir -p "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
gsettings set org.gnome.desktop.interface toolkit-accessibility true
gsettings set org.gnome.desktop.a11y.applications screen-reader-enabled true
pulseaudio --start --exit-idle-time=-1
pactl load-module module-null-sink sink_name=reader rate=24000 channels=1
pactl set-default-sink reader
pactl list short sinks > "$OUT/outputs.txt"
pactl set-default-source reader.monitor
openbox > "$RUNNER_TEMP/openbox.log" 2>&1 &
win=$!
frame="$RUNNER_TEMP/reader.log"
orca --version |tee -a "$OUT/environment.txt"
orca --debug --debug-file="$frame" --enable=speech --disable=braille > "$RUNNER_TEMP/orca.stderr" 2>&1 &
voice=$!
/usr/bin/python3 -u "$BASE/listen_events.py" > "$OUT/events.jsonl" 2> "$RUNNER_TEMP/reader-errors.log" &
tap=$!
shut_down() {
    kill -TERM "$voice" "$tap" "$win" || true
    wait "$tap" || true
    sleep 1
    grep -Ei '(SPEECH (OUTPUT|GENERATOR)|SPEAK( |:)|SAY ALL|LIVE REGION|dbfs|input below|below .?60|입력이|[0-9] 미만)' "$frame" |cut -c1-350 > "$OUT/utterances.txt" || true
    tail -c 2300 "$RUNNER_TEMP/orca.stderr" > "$OUT/orca-error.txt"
    tail -c 800 "$RUNNER_TEMP/reader-errors.log" > "$OUT/events-error.txt"
    tail -c 1500 "$frame" |cut -c1-350 > "$OUT/terminal.txt" || true
    wc -l "$OUT/utterances.txt" "$OUT/events.jsonl"
    grep -Ei '(SPEECH OUTPUT|dbfs|input below|입력이|[0-9] 미만)' "$OUT/utterances.txt" | tail -12 || true
    pulseaudio --kill || true
}
trap shut_down EXIT
sleep 4
kill -0 "$voice" "$tap"
node "$BASE/reader.cjs" 2>&1|tee "$OUT/browser.log"

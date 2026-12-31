#!/bin/bash
# How steady two tests are that failed once: what the picture test measures, alone and beside the whole suite, and whether the test of the cases stands still.
out="$1"; mkdir -p "$out"
if [ "$(uname)" = Linux ]; then sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq --no-install-recommends fonts-noto-cjk fonts-noto-color-emoji > "$out/fonts.txt" 2>&1; echo "fonts: $?"; fi
cp test/native.test.ts test/native.test.ts.was
sed -i 's|assert.ok(away.every(share => share < 0.01).*$|console.log("SHARES", width, away.map(share => share.toFixed(4)).join(" "))|' test/native.test.ts
grep -c SHARES test/native.test.ts
# Tells what is waited for when it is asked by a signal.
sed -i "s|^  let next = 0, alive = true\$|&\n  process.on('SIGUSR2', () => console.error('WAITING', JSON.stringify([...waiting.values()].map(one => one.method)), 'after', next))|" src/eyes/browser.ts
grep -c WAITING src/eyes/browser.ts
picture() { timeout 100 node --test-name-pattern='what lies behind things and beside them' test/native.test.ts 2>&1 | grep SHARES | sed "s/^/$1 /" >> "$out/shares.txt"; }
cases() { # who, how often
  for i in $(seq "$2"); do
    local at=$(date +%s%N) log="$out/cases-$1-$i.txt"
    node --test-name-pattern='where nobody is named' test/cases.test.ts > "$log" 2>&1 & local pid=$!
    for s in $(seq 90); do kill -0 $pid 2>/dev/null || break; sleep 1; done
    if kill -0 $pid 2>/dev/null; then kill -USR2 $pid; sleep 2; echo "$1 $i STOOD STILL $(grep WAITING "$log" | cut -c1-300)" >> "$out/cases.txt"; kill -9 $pid; pkill -9 -P $pid; else wait $pid; echo "$1 $i exit $? $(( ($(date +%s%N) - at) / 1000000 )) ms" >> "$out/cases.txt"; rm -f "$log"; fi
  done
}
for i in 1 2 3 4 5 6; do picture alone; done
cases alone 8
echo "alone done $(date +%T)"
# Beside the whole suite, with the picture test as it was written.
cp test/native.test.ts test/shares.ts; cp test/native.test.ts.was test/native.test.ts
picture() { timeout 100 node --test-name-pattern='what lies behind things and beside them' test/shares.ts 2>&1 | grep SHARES | sed "s/^/$1 /" >> "$out/shares.txt"; }
timeout 900 node --test --test-timeout=300000 > "$out/suite.txt" 2>&1 & suite=$!
( while kill -0 $suite 2>/dev/null; do picture beside; done ) & ( while kill -0 $suite 2>/dev/null; do cases beside-a 1; done ) & ( while kill -0 $suite 2>/dev/null; do cases beside-b 1; done ) &
wait
echo "== suite"; grep -E "^(✖|ℹ )" "$out/suite.txt" | sort | uniq -c | head -40
echo "== shares"; sort "$out/shares.txt" | awk '{key=$1" "$3; n[key]++; for(i=4;i<=NF;i++){v=$i; k=key" "(i-3); if(!(k in lo)||v<lo[k])lo[k]=v; if(!(k in hi)||v>hi[k])hi[k]=v}} END{for(key in n){printf "%s x%d:", key, n[key]; for(i=1;i<=20;i++) if(hi[key" "i]>0.0005) printf " %d=%s..%s", i, lo[key" "i], hi[key" "i]; print ""}}' | sort
echo "== cases"; sort "$out/cases.txt" | awk '{print $1, ($3=="exit" ? "exit "$4 : $0)}' | sort | uniq -c; awk '$3=="exit"{print $1, $5}' "$out/cases.txt" | sort -k1,1 -k2,2n | awk '{a[$1]=a[$1]" "$2} END{for(k in a) print k, a[k]}' | cut -c1-400

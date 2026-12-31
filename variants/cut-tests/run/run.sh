#!/bin/bash
# Takes away, one at a time, what turns something off in the code of a toolkit, and says whether the tests see that.
out="$1"; mkdir -p "$out"
sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq --no-install-recommends fonts-noto-cjk > "$out/fonts.txt" 2>&1; echo "fonts: $?"
N=src/native
tests() { timeout 200 node --test --test-timeout=120000 test/native-touched.test.ts > "$out/$1.txt" 2>&1; local how=$?; echo "$1: $([ $how = 0 ] && echo 'THE TESTS PASS' || echo 'the tests fail') $(grep -E '^(ℹ (pass|fail))' "$out/$1.txt" | tr '\n' ' ') $(grep -oE "(swift/|compose/|react-native/|lib/): [a-z]+ e[0-9]+|after [0-9]+ was touched|Expected[^.]*" "$out/$1.txt" | head -1)" | tee -a "$out/cut.txt"; }
cut() { local name="$1" file="$2"; cp "$file" /tmp/was.ts; node run/cut.mjs "$file" "$3" "${4:-}" && tests "$name" || echo "$name: not cut" | tee -a "$out/cut.txt"; cp /tmp/was.ts "$file"; }
tests "nothing taken away"
cut "SwiftUI" $N/swift/view.ts "if (means.disabled) code = changed(code, ['.disabled(true)'])"
cut "Compose, a button" $N/compose/view.ts "\${node.means.disabled ? 'enabled = false, ' : ''}"
cut "Compose, a field" $N/compose/words.ts "off = means.disabled && 'enabled = false'" "off = false"
cut "Flutter, a button" $N/flutter/view.ts "isEnabled: disabled && 'false', "
cut "Flutter, a field" $N/flutter/words.ts "isEnabled = means.disabled && 'false'" "isEnabled = false"
cut "React Native, a button" $N/react-native/view.ts "role && \`role=\"\${role}\"\`, disabled && 'disabled', " "role && \`role=\"\${role}\"\`, "
cut "React Native, a field" $N/react-native/view.ts "isOff = means.disabled" "isOff = false"
echo; cat "$out/cut.txt"; exit 0

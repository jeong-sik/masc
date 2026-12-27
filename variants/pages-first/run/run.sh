#!/bin/bash
# Sheets of several pages, drawn, held against each other, looked at, weighed and given out by the engine as it is. The first argument
# is where results go.
set -u
# The job is ended after 45 minutes, and what was found by then is to be kept.
END=1900
out="$1"; failed=""
# part NAME SECONDS COMMAND: what it says goes to NAME.txt too. macOS has no timeout.
part() {
  local name="$1" most="$2" began=$SECONDS left=$((END - SECONDS)); shift 2
  echo; echo "######## $name"
  if [ "$left" -le 0 ]; then echo "no time is left for it"; failed="$failed $name"; return; fi
  perl -e 'alarm shift; exec @ARGV or die "$!"' $((most < left ? most : left)) "$@" 2>&1 | tee "$out/$name.txt"
  [ "${PIPESTATUS[0]}" = 0 ] || failed="$failed $name"
  echo "$name took $((SECONDS - began)) s"
}
of() { echo --foundation "run/sheets/$1.txt" --fonts /tmp/fonts --lang ko; }
part draw-shop 240 node cli.ts draw run/sheets/shop.html $(of shop) --frames 390,1440 --out "$out/drawn"
part draw-shop-sizes 240 node cli.ts draw run/sheets/shop.html $(of shop) --frames '390 dark,visit 1080x1350' --out "$out/drawn-sizes"
part draw-orders 240 node cli.ts draw run/sheets/orders.html $(of orders) --frames 1440,390 --out "$out/drawn"
part draw-sign-up 240 node cli.ts draw run/sheets/sign-up.html $(of sign-up) --frames 390 --out "$out/drawn"
part leaves 400 node run/leaves.mjs "$out"
part lifted 200 node run/lifted.mjs "$out"
part weigh 900 node run/weigh.mjs "$out"
change() { local name="$1" sheet="$2" edits="$3"; shift 3; part "differ-$name" 200 node cli.ts differ "run/sheets/$sheet.html" "$edits" $(of "$sheet") "$@"; }
change header shop '[{"old":"<span class=\"sign\">느린빵</span>","new":"<span class=\"sign\">느린 빵집</span>"}]' --frames 390,1440
change one-page shop '[{"in":"menu","old":"바게트","new":"긴 바게트"}]' --frames 390,1440
change page-more shop '[{"put":"<main data-page=\"gift\"><title>선물</title><h1>빵을 선물하세요</h1><a href=\"order.html\" class=\"button\">예약하기</a></main>\n","where":"after","of":"order"}]' --frames 390
change page-less shop '[{"remove":"visit"}]' --frames 390
change page-renamed shop '[{"old":"data-page=\"visit\"","new":"data-page=\"way\""}]' --frames 390
change page-moved sign-up '[{"move":"branch","where":"before","of":"email"}]' --frames 390
change numbers sign-up '[{"put":"<main data-page=\"phone\"><title>전화</title><h1>전화번호를 알려 주세요</h1></main>\n","where":"after","of":"name"}]' --frames 390
change colour shop '[]' --after run/sheets/shop-green.txt --frames 390
change anew shop run/sheets/shop-anew.html --frames 390
change to-another shop '[{"move":"home:e8","where":"last","of":"visit"}]' --frames 390
look() { local name="$1" sheet="$2"; shift 2; part "look-$name" 120 node cli.ts look "run/sheets/$sheet.html" $(of "$sheet") --out "$out/looked" "$@"; }
look focus shop --state focus --frames 'order 390'
look hover-one shop --state hover --at menu:e1 --frames 390
look wrong sign-up --state wrong --frames 'email 390'
look open orders --state open --frames 'order 1440'
look long shop --stress long --frames 'menu 390'
look cases shop --cases '[{"state":"focus","at":"order:e1"},{"stress":"long","at":"order:e1"}]' --frames 390
# These two are to say why there is nothing to see. The second is about two pages at once.
part look-any 60 bash -c '! node cli.ts look run/sheets/shop.html --foundation run/sheets/shop.txt --fonts /tmp/fonts --lang ko --state focus --frames 390 --out "$0/looked"' "$out"
part look-two 60 bash -c '! node cli.ts look run/sheets/shop.html --foundation run/sheets/shop.txt --fonts /tmp/fonts --lang ko --cases "[{\"state\":\"focus\",\"at\":\"order:e1\"},{\"stress\":\"long\",\"at\":\"menu:e1\"}]" --frames 390 --out "$0/looked"' "$out"
if [ -n "$failed" ]; then echo "== DID NOT END:$failed"; exit 1; fi

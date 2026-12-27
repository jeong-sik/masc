#!/bin/bash
# What LibreOffice makes of a slide: first of everything that one is written with, asked one by one, and then of the letters of all designs, each in a box of its own at the place where the engine drew it.
set -u
out="$1"; began=$(date +%s)
limited() { local s="$1"; shift; perl -e 'alarm shift; exec @ARGV or die "$!"' "$s" "$@"; }
step() { echo; echo "== $1 (after $(($(date +%s) - began)) s)"; }
OFFICE=https://download.documentfoundation.org/libreoffice/stable/26.8.3/deb/x86_64/LibreOffice_26.8.3_Linux_x86-64_deb.tar.gz OFFICE_SUM=e7cd3538e85818ff9dd9bb65386769fde927011242aace5a144989f4000dcabf
ECMA=https://ecma-international.org/wp-content/uploads/ECMA-376-4_5th_edition_december_2016.zip ECMA_SUM=bd25da1109f73762356596918bf5ff8b74a1331642dba5f1c1d1dfc6bed34ecd
fetched() { curl -sSfL --retry 3 --max-time 400 -o "$1" "$2" && echo "$3  $1" | sha256sum -c -; }

sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq poppler-utils python3-venv libxml2-utils fontconfig libxinerama1 libxrandr2 libsm6 libxslt1.1 libcups2t64 libnss3 > /tmp/apt.log 2>&1 || tail -5 /tmp/apt.log
python3 -m venv /tmp/py && /tmp/py/bin/pip install --quiet pdfminer.six==20260107 fonttools==4.69.1 python-pptx==1.0.2 numpy pillow 2>&1 | tail -2; /tmp/py/bin/pip list 2>/dev/null | grep -i -E "pdfminer|fonttools|pptx|numpy|pillow"
# While the engine draws: the program that opens the files, Microsoft's own check, and the schemas.
( fetched /tmp/office.tar.gz "$OFFICE" "$OFFICE_SUM" && mkdir -p /tmp/office && tar xzf /tmp/office.tar.gz -C /tmp/office && sudo dpkg -i /tmp/office/*/DEBS/*.deb > /tmp/dpkg.log 2>&1 || tail -5 /tmp/dpkg.log
  fetched /tmp/p4.zip "$ECMA" "$ECMA_SUM" && unzip -q -o /tmp/p4.zip -d /tmp/p4 && unzip -q -o /tmp/p4/OfficeOpenXML-XMLSchema-Transitional.zip -d /tmp/xsd
  cp -r run/check /tmp/check && cd /tmp/check && dotnet build -c Release -o /tmp/checked --nologo -v quiet 2>&1 | tail -5 ) > /tmp/beside.log 2>&1 & beside=$!

step "the engine draws every design"
limited 900 node run/look.ts "$out" 2>&1; echo "it ended with $?"
step "the words of every design, the way a release will write them"
limited 600 node run/write.ts "$out" 2>&1; echo "it ended with $?"
step "the ruler, and every font by its name"
limited 60 node run/asks.ts "$out" "$out/typefaces.json" 2>&1; echo "it ended with $?"
wait $beside; cat /tmp/beside.log

step "the fonts, installed as people have them"
fonts="$HOME/.local/share/fonts/run"; limited 500 /tmp/py/bin/python run/fonts.py /tmp/fonts "$out/typefaces.json" "$fonts" "$out/letters.txt" run/asks.ts run/look.ts 2>&1; fc-cache -f; fc-list | grep -c "$fonts"

step "LibreOffice makes PDFs"
soffice=$(ls /opt/libreoffice*/program/soffice | head -1); mkdir -p /tmp/pptx /tmp/pdf; cp "$out/ruler.pptx" "$out/faces.pptx" /tmp/pptx/
for f in "$out"/*/runs.pptx; do cp "$f" "/tmp/pptx/$(basename "$(dirname "$f")").pptx"; done
for f in "$out"/*/words.pptx; do cp "$f" "/tmp/pptx/$(basename "$(dirname "$f")")-words.pptx"; done
for f in "$out"/*/whole.pptx; do cp "$f" "/tmp/pptx/$(basename "$(dirname "$f")")-whole.pptx"; done
"$soffice" --version
limited 700 "$soffice" --headless --norestore -env:UserInstallation=file:///tmp/office-home --convert-to 'pdf:impress_pdf_Export:{"UseLosslessCompression":{"type":"boolean","value":"true"},"ReduceImageResolution":{"type":"boolean","value":"false"}}' --outdir /tmp/pdf /tmp/pptx/*.pptx > /tmp/office.log 2>&1; echo "it ended with $?, $(ls /tmp/pdf | wc -l) PDFs of $(ls /tmp/pptx | wc -l) files"; grep -v -E "^convert |^Overwriting" /tmp/office.log | sort | uniq -c | head -20

step "held against what was asked for"
limited 700 /tmp/py/bin/python run/hold.py "$out" /tmp/pdf 2>&1; echo "it ended with $?"
pdffonts /tmp/pdf/ruler.pdf | awk 'NR > 2 { print $1 }' | sed 's/^[A-Z]*+//' | sort | uniq -c

step "the files against the schemas of ECMA-376-4"
held() { local to; to=$(mktemp -d); unzip -q "$1" -d "$to"; (cd "$to"; for part in $(find ppt -name '*.xml'); do case "$part" in ppt/theme/*) xsd=dml-main.xsd ;; *) xsd=pml.xsd ;; esac; xmllint --noout --schema "/tmp/xsd/$xsd" "$part" 2>&1 | grep -v ' validates$' | cut -c1-300 | head -4; done); rm -r "$to"; }
for f in "$out/ruler.pptx" "$out/faces.pptx" "$out/words/runs.pptx" "$out/words/words.pptx" "$out"/*/whole.pptx; do echo "$f: $(held "$f" | tee /tmp/refused.txt | wc -l) lines of complaint"; head -8 /tmp/refused.txt; done
step "and against what each Office can read, in Microsoft's own words"
dotnet /tmp/checked/check.dll "$out/ruler.pptx" "$out/faces.pptx" "$out/words/runs.pptx" "$out/words/words.pptx" "$out"/{boxes,shapes,effects,slide,photos,laundry-1,card,bars,h12-layers}/whole.pptx 2>&1 | head -90
step "read back by python-pptx"
/tmp/py/bin/python - "$out/ruler.pptx" <<'P'
import sys
from pptx import Presentation
p = Presentation(sys.argv[1]); print(p.slide_width, p.slide_height, p.core_properties.title)
for s in p.slides: print(s.slide_id, s.name, len(s.shapes), 'shapes', sum(x.has_text_frame for x in s.shapes), 'with words', sum(x.has_table for x in s.shapes), 'tables', sum(x.shape_type == 13 for x in s.shapes), 'pictures')
P
# Fonts lie in the pages of the engine, and nobody asked for them here.
rm -f "$out"/*/page.html; cp /tmp/pdf/ruler.pdf "$out/ruler.pdf"
step "all of it"; du -sh "$out"; ls "$out" | wc -l

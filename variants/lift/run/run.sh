#!/bin/bash
# What this run is asked for beside the tests. The first argument is where results go.
# It ends with 1 when a part failed or ran out of time, and when something that it
# reads did not come: what nobody looked at has not passed.
set -u
out="$1"; failed=""; got="$(mktemp -d)"
# The job is ended after 45 minutes. The tests before this take about 3.
END=2340

# part NAME SECONDS COMMAND: what it says goes to NAME.txt too. macOS has no timeout.
part() {
  local name="$1" most="$2" began=$SECONDS left=$((END - SECONDS)); shift 2
  if [ "$left" -le 0 ]; then echo "no time is left for $name"; failed="$failed $name"; return; fi
  perl -e 'alarm shift; exec @ARGV or die "$!"' $((most < left ? most : left)) "$@" 2>&1 | tee "$out/$name.txt"
  [ "${PIPESTATUS[0]}" = 0 ] || failed="$failed $name"
  echo "$name took $((SECONDS - began)) s"
}
missing() { echo "$1 did not come"; failed="$failed $1"; }

if [ "$(uname)" = Darwin ]; then
  # It takes twice as long here, so every second page that a model drew is left out.
  n=0; for page in run/pages/plain-*.html run/pages/tasteful-*.html; do [ $(((n + n / 4) % 2)) = 0 ] || rm "$page"; n=$((n + 1)); done
else
  # Most pages are in Korean, and this system has no font for it. The boxes in the place of letters are thinner than any ink.
  { sudo apt-get update -qq && sudo apt-get install -y -qq fonts-noto-cjk; } > /tmp/apt.log 2>&1 || { tail -5 /tmp/apt.log; missing fonts-noto-cjk; }
fi

echo "== what is read, from where it is public"
packages="$got/packages"
while read -r folder package; do
  mkdir -p "$packages/$folder"
  # A package that is only taken out of its file runs nothing.
  (cd "$packages" && npm pack --silent --ignore-scripts "$package" > /dev/null && tar -xzf ./*.tgz -C "$folder" --strip-components=1) || missing "$package"
  rm -f "$packages"/*.tgz
done <<'LIST'
radix-ui-colors @radix-ui/colors@3.0.0
open-props open-props@1.7.23
primer-primitives @primer/primitives@11.10.1
shopify-polaris-tokens @shopify/polaris-tokens@9.4.2
bootstrap bootstrap@5.3.9
picocss-pico @picocss/pico@2.1.1
shoelace-style-shoelace @shoelace-style/shoelace@2.20.1
salt-ds-theme @salt-ds/theme@1.50.0
dtcg-examples dtcg-examples@1.1.3
tailwindcss tailwindcss@4.3.5
fumadocs-ui fumadocs-ui@17.0.7
flowbite flowbite@5.0.0
heroui-styles @heroui/styles@3.2.9
yaml yaml@2.9.1
LIST

# Of a repository only the files that fit, and nothing else.
designs="$got/designs"
while read -r folder repository commit files; do
  (git init -q "$designs/$folder" && cd "$designs/$folder" && git remote add origin "https://github.com/$repository" && git sparse-checkout set --no-cone "$files" \
    && git fetch -q --depth 1 --filter=blob:none origin "$commit" && git -c advice.detachedHead=false checkout -q FETCH_HEAD) || missing "$repository"
done <<'LIST'
brands VoltAgent/awesome-design-md 990a5dcc995de6690a4af28ad65c2cad0b2eb475 /design-md/*/DESIGN.md
japan kzhrknt/awesome-design-md-jp 853d1624776398eb85b5d5456886986907589aa9 /design-md/*/DESIGN.md
examples google-labs-code/design.md 326ec860e51fce0241ce4d750df0fe880a374759 /examples/**/DESIGN.md
LIST

# One photograph as eight cameras held it, twice, and then photographs, paintings, prints and posters in the public domain or under CC0.
pictures="$got/pictures"; mkdir -p "$pictures"
bring() { curl -fsSL --retry 4 --retry-all-errors --retry-delay 4 --max-time 120 -A 'picture-reader/1.0' -o "$pictures/$1.jpg" "$2" || { rm -f "$pictures/$1.jpg"; missing "$1.jpg"; }; }
for shape in Landscape Portrait; do for i in 1 2 3 4 5 6 7 8; do
  bring "${shape}_$i" "https://raw.githubusercontent.com/recurser/exif-orientation-examples/219294e144531b0c01247913cb58b6f5531b5081/${shape}_$i.jpg"
done; done
while read -r name address; do bring "$name" "$address"; done <<'LIST'
aelst https://thumb.wikimedia.org/wikipedia/commons/thumb/8/87/Willem_van_Aelst%2C_Stilleben_M%C3%A5ltidsstykke_med_s%C3%B8lvkande%2C_1657%2C_KMS379%2C_Statens_Museum_for_Kunst.jpg/1280px-Willem_van_Aelst%2C_Stilleben_M%C3%A5ltidsstykke_med_s%C3%B8lvkande%2C_1657%2C_KMS379%2C_Statens_Museum_for_Kunst.jpg
claesz https://thumb.wikimedia.org/wikipedia/commons/thumb/0/07/%27Still-life_%28Ontbijtstuk_with_Berkemeyer%29%27_by_Pieter_Claesz.%2C_Cincinnati.jpg/1280px-%27Still-life_%28Ontbijtstuk_with_Berkemeyer%29%27_by_Pieter_Claesz.%2C_Cincinnati.jpg
calendar https://thumb.wikimedia.org/wikipedia/commons/thumb/d/d2/Briefly_Abridged_Calendar_of_1873%2C_Hiroshige_Museum_of_Art.JPG/1280px-Briefly_Abridged_Calendar_of_1873%2C_Hiroshige_Museum_of_Art.JPG
fireworks https://upload.wikimedia.org/wikipedia/commons/e/e3/Fireworks_at_Ryogoku_%28Ryogoku_Hanabi%29%2C_No._98_from_One_Hundred_Famous_Views_of_Edo.jpg
shower https://upload.wikimedia.org/wikipedia/commons/c/cc/Hiroshige_Atake_sous_une_averse_soudaine.jpg
canyon https://upload.wikimedia.org/wikipedia/commons/3/3e/Grand_Canyon_poster_1938.jpg
cascades https://thumb.wikimedia.org/wikipedia/commons/thumb/e/e4/North_Cascades_National_Park_Poster%2C_1972.jpg/1280px-North_Cascades_National_Park_Poster%2C_1972.jpg
wildlife https://upload.wikimedia.org/wikipedia/commons/a/a1/Don%27t_kill_our_wild_life%2C_WPA_poster%2C_1936-40.jpg
zion https://upload.wikimedia.org/wikipedia/commons/2/2d/Zion_National_Park_poster_1938.jpg
zoo https://thumb.wikimedia.org/wikipedia/commons/thumb/7/76/The_national_parks_preserve_wild_life%2C_WPA_poster%2C_ca._1938.jpg/1280px-The_national_parks_preserve_wild_life%2C_WPA_poster%2C_ca._1938.jpg
loaf https://thumb.wikimedia.org/wikipedia/commons/thumb/7/7e/Lemon_and_lavender_Bread_%28Unsplash%29.jpg/1280px-Lemon_and_lavender_Bread_%28Unsplash%29.jpg
lonely https://thumb.wikimedia.org/wikipedia/commons/thumb/1/19/Aloneness_or_Loneliness%3F_%283033873597%29.jpg/1280px-Aloneness_or_Loneliness%3F_%283033873597%29.jpg
LIST

echo "== pages: the same picture with names in the place of values"
part pages 1500 node run/lift.ts "$out"
echo "== the same pages as they go out, and as sites that wear their release, read once more"
part again 500 node run/again.ts "$out"
echo "== style sheets of real design systems"
part css 300 node run/css.ts "$out" "$packages"
echo "== tokens of real design systems, against another reader of the same files"
part tokens 300 node run/tokens.ts "$out" "$packages"
echo "== themes of Tailwind, against what Tailwind itself makes of them"
part themes 300 node run/themes.ts "$out" "$packages"
echo "== DESIGN.md files that people have published, against another reader of YAML"
part designmd 600 node run/designmd.ts "$out" "$packages" "$designs"
echo "== pictures of which a browser knows the size and draws nothing"
# What looks for them is a change of its own beside this one, and has a run of its own in runs/empty.
if grep -q isClear src/eyes/inside.ts; then part empty 120 node run/empty.ts; else echo "this engine does not look for them yet"; fi
echo "== pictures, against what the pages say that they show"
part pictures 900 node run/pictures.ts "$out" "$pictures"

echo "== the command line: a page and then its own foundation under it, a DESIGN.md and what it decides drawn without any page, and a picture"
cli="$out/cli"
part cli-page 200 node cli.ts lift run/pages/korean.html alley-books --lang ko --out "$cli"
part cli-draw 200 node cli.ts draw "$cli/alley-books.html" --foundation "$cli/alley-books.txt" --lang ko --frames 390,1440 --fonts /tmp/fonts --out "$cli/drawn"
part cli-css 200 node cli.ts lift run/tokens.css field --out "$cli"
part cli-design 200 node cli.ts lift run/clay.md clay-cups --lang en --out "$cli"
part cli-specimen 200 node cli.ts draw "$cli/clay-cups.txt" --lang en --frames 390,1440 --fonts /tmp/fonts --out "$cli/drawn"
part cli-picture 200 node cli.ts lift "$cli/drawn/alley-books.1440.webp" alley-books-seen --out "$cli"

if [ -n "$failed" ]; then echo "== FAILED:$failed"; exit 1; fi
echo "== every part passed"

#!/bin/sh
# Draws all PDFs of three folders with the Ghostscript of this system: sh draw.sh FOLDER OUT
mkdir -p "$2"; gs --version > "$2/version"
for fine in 100 200 300; do for way in made first now; do for file in "$1/$way"/*.pdf; do
  name="$way.$(basename "$file" .pdf).$fine"
  gs -q -dNOPAUSE -dBATCH -dSAFER -sDEVICE=png16m -dTextAlphaBits=4 -dGraphicsAlphaBits=4 -r$fine -sOutputFile="$2/$name.png" "$file" > "$2/$name.txt" 2>&1 || echo "$name ended with $?" >> "$2/said"
  [ -s "$2/$name.txt" ] && { echo "$name: $(head -c 300 "$2/$name.txt" | tr '\n' ' ')" >> "$2/said"; }
done; done; done
chmod -R a+rwX "$2"

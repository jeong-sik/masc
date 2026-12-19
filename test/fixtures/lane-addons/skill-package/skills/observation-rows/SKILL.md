---
name: observation-rows
description: Read selected Lane observation rows with their source coverage and original evidence.
---

1. Inspect the existing Lane rows and select exact row IDs.
2. Read `references/notes.md` through `keeper_skill` with this skill's exact
   reference and `file`.
3. Optionally read `scripts/summarize.sh` the same way. The reader returns
   bytes and their SHA-256; it does not run the script.

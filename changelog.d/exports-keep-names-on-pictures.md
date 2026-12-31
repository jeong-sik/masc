### Fixed

- A page exported to Word, Hangul, PowerPoint or Markdown keeps the names that stand on a picture inside that picture. They were cut at its edge and came out once more as loose lines below it. A box with `role="img"` that holds a drawing is now one picture with everything in it.
- A drawing that comes after a stored picture is exported whole. It was taken from the wrong place on the page, because the stored picture had already lost its size.
- A row of won and lost dots (`.masc-run`) stays on one line in an exported document.

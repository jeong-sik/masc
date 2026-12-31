### Fixed

- A page exported to Word, Hangul, PowerPoint or Markdown shows the pictures that a reader scrolls to. From the second slide of a sideways deck on, and further down a box that scrolls, they came out blank. A picture wider than its box lost its end and took in what stands beside the box.
- Words that stand in a table cell together with a picture stay words. With `role="img"` around both, the cell of an Excel sheet came out empty, and a cell that had the role itself was missing from its row. In the other formats the picture keeps the name that the box gave it.
- Both need the new converter image. `scripts/install-local-build.sh` renews it. After another way of installing, run `masc document-renderer-setup`.

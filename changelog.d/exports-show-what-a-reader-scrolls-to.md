### Fixed

- A page exported to Word, Hangul, PowerPoint or Markdown shows the pictures that a reader scrolls to. From the second slide of a sideways deck on, and further down a box that scrolls, they came out blank. A picture wider than its box lost its end and took in what stands beside the box.
- Words that stand in a table cell together with a picture stay words. With `role="img"` around both, the cell of an Excel sheet came out empty, and a cell that had the role itself was missing from its row.

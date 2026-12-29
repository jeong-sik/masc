### Performance

- The engine of Design Studio shares the widths of a page out between two pages, and looks at both
  beside each other. Two sample pages at 390 and 1440 took a quarter to a third less time to draw, on
  Linux with four processors and on macOS with three.

### Fixed

- A drawing at a single width tells the fonts of that width. It told those of the last width that
  nobody had asked to see.

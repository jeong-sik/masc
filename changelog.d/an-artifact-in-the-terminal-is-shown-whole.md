### Fixed

- Long lines of an artifact are shown whole in the terminal. The raw view, and JSON in the media viewer, used to cut them at the right edge. They now go on in the next row, with line numbers in the raw view.
- Searching in an artifact marks the lines it finds in Markdown, JSON and the raw view, as it did in HTML. It also finds a word that the edge splits over two rows.
- Scrolling past the end of a Markdown artifact to its revision history moves the text up. The history used to slide over the last lines.

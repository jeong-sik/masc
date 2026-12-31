### Added

- HTML artifacts have two lists for items with a value: `.masc-rows` puts a name, a large value and a sentence in each row, and `.masc-ranks` leads the eye from a name to its value with dots.
- HTML artifacts can tell a few things large, one on each screen. `.masc-story` has bands that run from edge to edge, tiles of different sizes that each hold one number or picture, a table for two things side by side, a row of dots for what happened in order, and bars for a ranking. The design skill has a guide and a complete page for it.

### Changed

- Titles in HTML artifacts are larger next to the text. Cards and callouts are plain surfaces without an outline, and make their colour from the text and page colours. A page that set `--bg-1` on `:root` to colour them now sets it on the class: `.masc-card, .masc-callout { --bg-1: … }`.
- Tables, figures, charts, `<details>`, key numbers, name–value lists and timeline steps in HTML artifacts no longer stand in rounded boxes. Type size, space and thin lines separate them. Tables also lose the lines between columns, the shade on every other row and the highlight under the pointer. New words and questions in a lesson are set apart by lines too. Code keeps its box. Pages already published change the same way unless they style these parts themselves.

### Fixed

- A heading in an HTML artifact no longer stays alone at the foot of a printed page, and the header of a table shows the line under it.

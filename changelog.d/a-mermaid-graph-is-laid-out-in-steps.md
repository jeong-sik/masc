### Fixed

- A Mermaid diagram in the TUI that has a hexagon (`A{{…}}`) is drawn. One hexagon made the whole diagram fall back to its source.
- A Mermaid diamond in the TUI keeps its right border and shows one pair of brackets around its label.
- A dotted or thick Mermaid edge that passes a layer keeps its stroke beside the boxes of that layer, where it was drawn as a solid line.
- Naming a nested Mermaid subgraph in an edge no longer draws a second, empty box with the same name.
- In a Mermaid sequence diagram the TUI names `and` and `option` sections by their own word, where it said `else`, leaves no blank rows for a `box`, and no longer moves participants further apart for each further note on the same one. A block without its `end`, or an `end` or `else` outside a block, is reported with its line.

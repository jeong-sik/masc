### Fixed

- Terminal UI: in a Goal or Task opened on the whole screen, a click goes to the part drawn under the mouse. It used to split the card in half, so a click low in the description of a Task went to its verification.
- Terminal UI: going back up a list of a zoomed Goal moves the selection within the rows shown. It used to stay on the bottom row for a while and the list slid instead.
- Terminal UI: a verification and its raw JSON each stop at their own last line. The shorter one used to count keys past its end, so the first keys back up did nothing.
- Terminal UI: when the last Task of the list is open on the whole screen and leaves the list, the screen says that no Task is selected. It used to show another Task that no key acted on.

### Added

- A cell of a page can carry a formula beside the number it shows, as `data-masc-formula="=C3*D3"`. The exported Excel sheet holds the formula, so its amounts follow when somebody changes a count. A formula that does not give the shown number, or that is more than arithmetic with `SUM`, `AVERAGE`, `MIN`, `MAX` and `ROUND` on the cells of its own table, stays out: the cell keeps the number, and a note on it says why.

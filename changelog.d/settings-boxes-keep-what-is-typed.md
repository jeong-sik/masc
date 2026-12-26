### Fixed

- Dashboard settings: a number box without a unit picker keeps a zero typed after the decimal point. The box rewrote its text at every key, so `0.305` was saved as `0.35`, and `0.05` became `5`, which most of these settings refuse.
- Dashboard settings: a box that takes one item on each line, such as the Keepers whose work TypeSafe AI does not get, keeps the line that Enter opens and a space inside an item. Before, `alice`, Enter, `bob` was saved as the one name `alicebob`.

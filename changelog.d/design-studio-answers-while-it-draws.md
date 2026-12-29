### Changed

- Design Studio answers while it draws. Before, a Keeper's `design_draw` or `design_edit` held up
  every other call to the installation for up to ten seconds, also the board of a person who only
  wanted to look. A worker of another Lane Add-on can do the same with the `lane_wait` port that
  `docs/guides/lane-addon-toml.md` describes.
- A Keeper's call to Design Studio waits up to thirty seconds for its drawing, no longer ten. So
  it gets most drawings with its first answer and does not have to call again.

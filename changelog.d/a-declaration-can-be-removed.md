### Added

- `masc_lane_declaration_save` and `POST /api/v1/lane-addons/declaration` take `mode = "remove"`. It deletes a Lane Add-on's declaration at the exact revision that was read, also when the Add-on is off or its file does not load.

### Changed

- Music Studio prepares the MIDI mix in a dedicated browser worker during playback and export. When editing notes on independent MIDI tracks it reuses the unchanged tracks. Browsers that block workers can still prepare the mix on the page.

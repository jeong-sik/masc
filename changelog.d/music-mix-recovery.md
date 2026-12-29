### Performance

- Music Studio retains independent MIDI tracks for later edits when a playback worker fails and the browser prepares the mix on the page.

### Fixed

- After a playback worker fails, Music Studio tries to start a new one when you play another project. Stopping and replaying the same song keeps the working fallback.

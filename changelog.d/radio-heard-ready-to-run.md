### Changed

- The program that listens to the podcasts a radio station chose is now `masc-addon-worker radio-heard`, so every MASC install brings it. It was `masc-radio-heard`, which no release and no install carried. No station starts it yet.

### Fixed

- An `ffmpeg` or `masc` that is there and cannot be run no longer ends the radio's listening program. The episode is tried again the next time the program is asked to listen, as when `ffmpeg` or `masc` is missing.
- `heard-programmes.toml` with one feed under two ids is refused. Each episode would have been transcribed and paid for twice.
- A feed with more than a hundred attributes on an element, or with elements more than a hundred deep, is refused at once. Reading 32,000 attributes took 15 seconds, and twice as many take four times as long.

### Upgrade notes

- Radio registers a Spotify link without `spotify.toml` only when
  `radio_media` gives its `duration`, and it leaves out local files whose
  length `ffprobe` cannot read.

### Fixed

- Radio no longer stores a song whose length it could not read as 3:30 or
  3:00. `radio_search` and `radio_media` list it in `unregistered`, SoundCloud
  lengths are read with `yt-dlp`, and `radio_media` registers a link or file
  with a given `duration`.

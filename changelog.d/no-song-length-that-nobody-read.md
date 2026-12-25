### Upgrade notes

- Radio registers a Spotify link without `spotify.toml` only when
  `radio_media` gives its `duration`, leaves out local files whose length
  `ffprobe` cannot read, and needs `yt-dlp` to register YouTube or SoundCloud
  links through `radio_search` (YouTube links can still be registered with
  `radio_media` and a `duration`).

### Fixed

- Radio no longer stores a song whose length it could not read as 3:30 or
  3:00. `radio_search` and `radio_media` list it in `unregistered`, SoundCloud
  lengths are read with `yt-dlp`, and `radio_media` registers a link or file
  with a given `duration`.

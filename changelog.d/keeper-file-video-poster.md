### Added

- A Keeper can request the first frame of a Slack or Discord video with
  `keeper_surface_read(mode="file", video_poster=true)`. The same writer
  and channel checks apply. A video stays a reference by default.
  A missing or unusable renderer returns an unavailable reading.

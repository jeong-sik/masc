### Fixed

- Radio no longer reads a song service that did not answer as one without the
  song: `radio_search` names it in `unanswered`, the recording is looked up
  again after 15 minutes, and the request page says that the search failed.
- An error in `music-reserve.json` no longer switches the radio's music
  reserve off without a word. The last valid settings stay in force, and
  `radio_status` shows the error as `music_reserve.config_error`.
- One failed read of the radio station's database no longer ends the loops
  that follow the reading list, the station clips and the next-day plans. They
  log the error and check again, and a background task that ends with an error
  is logged.
- When the Spotify player on the station's computer does not pause, the radio
  logs the failure and answers the stop request with an error instead of
  `stopped`. The next stop request sends the pause again.

### Fixed

- Radio no longer says that Apple Music or iTunes does not have a song when the
  store of one country gave no answer and the others did not have it. The
  recording is looked up again after 15 minutes instead of an hour or a day.
- `radio_search` names Apple Music in `unanswered` whenever one of its stores
  gave no answer, also when another store had songs, and asks again the next
  time instead of repeating those songs for ten minutes. An answer without a
  list of songs from Apple Music, iTunes or Spotify counts as no answer too.

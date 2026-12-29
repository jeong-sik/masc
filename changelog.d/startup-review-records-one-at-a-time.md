### Performance

- Starting the server no longer holds every retained review record in memory at
  once. The recovery of unfinished reviews and the cleanup of old review
  executions now read the records one at a time and keep only what they need.

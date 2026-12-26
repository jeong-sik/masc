### Fixed

- Terminal UI: keeping the Runtime screen open no longer makes the server
  rewrite the month's Keeper totals about once a second. The server keeps what
  it has counted and reads only the rows added since, also after a full day
  file is renamed. The first read after this update counts the whole month
  again, so it takes longer than usual.

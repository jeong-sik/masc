### Performance

- Server startup no longer reads every retained review record to look for
  review folders it can remove. It reads them only when a folder has no request
  body in the store.

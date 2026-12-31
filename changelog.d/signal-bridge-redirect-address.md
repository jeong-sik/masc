### Changed

- The signal bridge judges a redirect by the address it reached the redirecting
  server at. A server reached at a public address cannot redirect to a private
  one, also when its name stands for both.
- The signal bridge treats a public address of the computer it runs on as this
  computer. A server elsewhere, on the private network too, cannot redirect to
  it.

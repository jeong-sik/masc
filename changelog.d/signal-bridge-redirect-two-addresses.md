### Fixed

- A server whose name stands for a public and a private address can redirect
  within itself again when the signal bridge reached it at the public one. The
  bridge then goes on to the public address alone.
- The signal bridge treats every address of the computer it runs on as this
  computer. While the server cannot read these addresses, the bridge's HTTP
  checks and event streams stop, except those to a loopback address.
- WebFetch no longer blames the URL when the server could not read its own
  addresses to compare an IP address with.
- The server log says once why these addresses could not be read, and not again
  for every request.

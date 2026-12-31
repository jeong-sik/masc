### Changed

- MASC does not connect to an address of the computer it runs on when it
  fetches a web page, link preview, image or podcast, delivers a webhook or a
  web push, uses object storage, or relays a connection that a Keeper's
  allowlist permits. This covers IPv4 and IPv6. It also refuses the IPv6 addresses of other devices on
  a network the computer is attached to. An object store or webhook receiver at
  such an address is therefore refused as well.
- The signal bridge does not follow a redirect from a public address to one of
  these addresses.

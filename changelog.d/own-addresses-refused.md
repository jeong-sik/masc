### Changed

- MASC does not connect to an address of the computer it runs on when it
  fetches a web page, link preview or image, delivers a webhook, uses object
  storage, or relays a connection that a Keeper's allowlist permits. This
  covers IPv4 and IPv6. It also refuses the IPv6 addresses of other devices on
  a network the computer is attached to. An object store or webhook receiver at
  such an address is therefore refused as well.

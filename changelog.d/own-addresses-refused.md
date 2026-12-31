### Changed

- MASC does not connect to an address of the computer it runs on when it
  fetches a web page, link preview or image, delivers a webhook, uses object
  storage, or relays a connection that a Keeper's allowlist permits. This
  covers IPv4 and IPv6. An object store or webhook receiver on the same
  computer is therefore refused as well.

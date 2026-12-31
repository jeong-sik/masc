### Changed

- When the server cannot read its own addresses, the egress proxy answers 503
  and says it cannot tell whether the destination is public. It used to answer
  403 and call the address non-public.
- The reason it could not read them goes to the server log. The reply to
  whoever asked for the address no longer carries it.

### Fixed

- Large uploads such as GraphQL usage reports now reach the HTTP client in bounded writes, avoiding a TLS polling error when the receiver drains the request slowly.

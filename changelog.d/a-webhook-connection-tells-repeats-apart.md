### Added

- An inbound `[[webhooks]]` connection that uses `hmac_sha256_v1` or `bearer_v1` can declare `event_key`, a list of JSON Pointers such as `["/orderId", "/status"]`. Deliveries with the same values there are one event, also when the rest of the body differs: the Keeper is told once, and each repeat adds a receipt time. Nothing changes for a connection without `event_key`: a delivery that names no ID is a new event each time. So is one that lacks a declared field. The connection form of the dashboard has a field for it.

### Fixed

- The iPhone Shortcuts steps in the Patchbay trigger wizard no longer say that a request with an unchanged body is received only once. A request without an `id` is a new event each time.

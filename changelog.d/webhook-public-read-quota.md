### Fixed

- Keeper turns check the current webhook connection for every delivery, including when two notifications share a public PR lookup. A changed connection or signing key prevents earlier receipts from supplying inline content.
- Anonymous GitHub PR lookups respect GitHub's rate limit across Keeper turns in the same server process. During a wait, the Keeper still receives the signed PR details with the current state marked `rate_limited`.

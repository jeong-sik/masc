### Fixed

- Anonymous GitHub PR lookups respect GitHub's rate limit across Keeper turns in the same server process. During a wait, the Keeper still receives the signed PR details with the current state marked `rate_limited`.

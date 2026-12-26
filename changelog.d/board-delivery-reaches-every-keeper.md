### Fixed

- A Board post still reaches every Keeper it addresses when its writer's request is cancelled while the server lists the stored Keepers, before the first of them is reached. A Keeper that resumes while a post is being queued for it is woken at once instead of at its next tick.
- The dashboard's tool quality panel gives one answer per request when the tool-call ledger cannot be read. The ledger used to be read a second time, and the two reads could disagree.

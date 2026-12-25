### Fixed

- A Task whose creation was saved is reported as created when announcing it fails. The announcement goes out after the Task list and Goal locks are released, so it can no longer hold up the Keeper it mentions.
- The recovery of queue transitions no longer waits for a Keeper's intake inside the shared worker pool, where the holder may need the same worker. Neither do linking a Task to a Goal, the Goal confirmation, pending Goal measurements and the wakes after a saved Lane subscription.

### Changed

- By default, an idle Keeper sees new Tasks, unaddressed Board posts, reactions, votes and Task approvals at its next wake. A matching Patchbay `task_created` cable with `wake = "now"` can wake it immediately.

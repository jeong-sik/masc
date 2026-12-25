### Fixed

- In Auto Judge mode, `git ls-files`, `git ls-tree`, `git describe`, `git merge-base`, `git cherry` and `git name-rev` are now judged like `git status` and the other git reads, and so are the less common forms of `git rev-parse`. Where commands can run in the observation box, they run there and wait for no approval. Elsewhere they go to the judge first. `git rev-parse HEAD` and `git rev-parse --show-toplevel` are still answered at once.

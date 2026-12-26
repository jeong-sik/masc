### Performance

- Checking that a Keeper's path stays inside its folder is now one job on a system thread. Each symbolic-link lookup used to go there and back on its own, and the final folder check ran on the server's main domain.

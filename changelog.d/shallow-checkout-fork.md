### Upgrade notes

- Reload an open dashboard and restart an open terminal. An earlier one cannot
  read the changed files of a shallow checkout whose beginning was not fetched.

### Fixed

- **Changed files** in a Keeper's **Files** tab lists what was committed also
  in a shallow checkout (`git clone --depth 1`), where the work began at a
  commit the default branch was at when it was fetched. It used to say that the
  checkout and the default branch share no commit. Where the beginning was not
  fetched, it now says so.

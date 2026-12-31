### Upgrade notes

- Reload an open dashboard and restart an open terminal. An earlier one cannot
  read the changed files of a shallow checkout that does not hold where its
  work began.

### Fixed

- **Changed files** in a Keeper's **Files** tab lists what was committed in a
  shallow checkout (`git clone --depth 1`) only where the history it holds
  proves where the work left the default branch. Elsewhere it says that this is
  not known. It used to say that the two share no commit, or to list files that
  other people had changed.

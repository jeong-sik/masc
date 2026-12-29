### Changed

- A Keeper that goes on after an approval, a retry or a restart no longer encodes its whole history again when it saves the checkpoint it just read: only the messages it adds are encoded. The stored history is the same.

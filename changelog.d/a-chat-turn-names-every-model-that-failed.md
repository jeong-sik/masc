### Fixed

- When every model of a Keeper fails in a conversation, the Keeper's state names each of them with its cause. It showed only the last cause without the model, for example one account without credit after seven that were not signed in. The turns that a Keeper takes by itself already did this.
- The approval state of a Keeper is `unavailable` while its approval record cannot be read. It was `idle`.
- What a cancelled `Execute` had written so far is removed from `.masc/execute_output`, and the server clears that folder when it starts. The files hold the output as the command wrote it, before secret values are taken out, and those of a cancelled call or a stopped server stayed.
- A repository that someone pauses, edits or removes while the server syncs another one stays that way. The sync wrote back what it had read before.
- The server log warns when the work volume that a Keeper last ran on is gone. It had one `INFO` line for that, the same as for a volume that was never made, and the Keeper went on with an empty volume.
- On a machine with few processor cores, the first turns after a start no longer wait until the records of earlier turns are read.

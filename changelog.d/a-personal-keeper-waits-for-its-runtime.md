### Fixed

- A personal Keeper with the activation mode `autonomous` takes no turn of its
  own before its owner has assigned it a Runtime. It opened one at every wake,
  and each failed and used up a turn number. After `masc_my_keeper_assign` it
  begins by itself, as a rule within five minutes, with what waited in its
  queue.
- The waiting list says `assign_a_runtime` for what is queued for such a Keeper.
  It said that the Keeper would take it.
- While no model is loaded, for example before setup is finished,
  `masc_operator_snapshot` lists the Keepers with a `runtime_id` of `null`. It
  reported every one of them as a Keeper it could not read.

### Removed

- `primary_model` of a Keeper in `masc_operator_snapshot`. It repeated
  `runtime_id`: a script that reads it takes `runtime_id`.

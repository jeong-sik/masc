(** Check one historical snapshot against its committed SHA-256.
    The candidate contains only ordinary facts. Private contents, lost
    initial payloads or insufficient order evidence can prevent a match. *)
val matches
  :  initial:Keeper_memory_os_types.fact list
  -> earlier:Librarian_formation_row.commit list
  -> rewrite:Librarian_formation_row.commit
  -> detail:Librarian_memory_change.t
  -> expected:int
  -> bool

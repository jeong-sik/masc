(** Active public claims now and at the end of a requested window.
    The snapshot, sequence head and classified changes must all come from
    the same SQLite read transaction. *)
val counts
  :  snapshot:World_memory_store.consistent_snapshot
  -> verified:bool
  -> head:int
  -> range:Librarian_history_window.range
  -> (World_memory_types.change_event * World_memory_store.shared_change) list
  -> int * int option

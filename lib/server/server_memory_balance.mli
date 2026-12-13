(** The current count and the count at the last selected change can differ.
    All inputs must come from one ordinary snapshot and one bounded history
    read. Each change must be reversible over the ordinary IDs, including
    the ones it reobserved. The latest rewrite must agree with the dated
    snapshot change. Callers must discard a result if the response drops rows. *)
val keeper
  :  snapshot:(Keeper_memory_os_current.t * string) option
  -> range:Librarian_history_window.range
  -> history:Librarian_history_window.t
  -> diff:Librarian_history_diff.t
  -> formation:Librarian_history_window.formation option
  -> int option

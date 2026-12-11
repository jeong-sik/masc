(** Fresh provider reads for a cable turn's exact checked-out work reference.
    Uses the already declared repository reader; never a cached poll and never
    a Keeper-name guess from a commit author. *)
val read :
  github:Lane_addon_records.github ->
  Keeper_code_progress.work_ref ->
  (Keeper_code_progress.pull list, string) result
val install : unit -> unit

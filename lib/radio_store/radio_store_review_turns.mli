(** Read from the same transaction that admitted the script page.
    A revision stores references, never a second copy of a reply. *)

val previous :
  Radio_store_database.t -> Radio_store_script.kept -> Radio_store_script.version ->
  string -> (Yojson.Safe.t option, string) result
(** [Script_pages.context.previous] for an explicit reference to
    an earlier exchange which aired. *)

val editing : Radio_store_script_pages.detail -> bool
(** An editor's invitation to the latest revision under review. *)

val prepared :
  Radio_store_database.t -> Radio_store_clock.context -> Radio_store_script_pages.detail ->
  (Yojson.Safe.t option, string) result
(** In [Script_pages.context.more], read the answer still queued on
    this programme. Require the same last turn, current sharing and
    a live station. Never search earlier turns after a withdrawal. *)

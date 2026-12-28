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

val controller_ready : Radio_store_database.t -> generation:int -> unit
(** Observe the host's generation after the authenticated tools reply.
    This never queries the outbox or starts a delivery. *)

val stop : Radio_store_database.writing -> (unit, string) result
(** Clear pending observations when leaving live mode. *)

val independent_passage : id:string -> editor:string -> Radio_store_briefs.passage option -> bool
(** The exact passage, still available and made by somebody else. *)

type receipt
val receipt :
  Radio_store_script_pages.detail -> passage:Radio_store_briefs.passage option -> receipt option
(** Prepare an observation during the authorized read, using the
    actual passage selected for the reply. Preparation is not delivery. *)

val returned : Radio_store_database.t -> generation:int -> receipt -> unit
(** Only after the complete current revision has been written to the
    authenticated host. The same generation, revision and event must
    still be watched. A late reply cannot acknowledge a newer invitation. *)

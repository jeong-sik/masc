(** The hub topic of an event about one Keeper (RFC
    keeper-events-reach-their-readers D1). *)

val of_keeper_name : string -> Sse_about.t option
(** [Some (Keeper engine_name)] when [name] is an engine name. Otherwise
    [None], after logging an error: no reader rule can name a reader for such
    a name, so its event is not sent. *)

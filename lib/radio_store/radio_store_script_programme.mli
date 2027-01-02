(** The editorial queue of the programme in one clock snapshot. *)

type t = private { id : string; context : Radio_store_fields.fields }

val of_context : Radio_store_clock_context.context -> (t, string) result
(** Derive this separately from the playout key. A new set of credits,
    language, source policy or booking changes the editorial queue. *)

val reply : t -> ask:string -> (t, string) result
(** An answer has its own queue for that exact invitation. *)

val assigned :
  Radio_store_database.t -> Radio_store_clock_context.context -> outputs:string list -> reader:bool ->
  string -> (bool, string) result
(** Check the active channel, review and return lines, presenter and
    substitute. Only a newsreader can use the newsroom assignment. *)

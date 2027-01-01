(** Presenter changes. The caller uses the context of this channel's
    clock tick, after admitting the presenter, in the same transaction. *)

type preparation = private { channel : string; host : string; start : int; until : int }

val incoming :
  Radio_store_database.t -> Radio_store_clock.context -> current:bool ->
  (preparation option, string) result
(** Look up the immediate successor without booking them. Recheck this
    against the current programme before delivering a preparation. *)

val lines :
  outputs:string list -> returns:(string -> string option) -> string ->
  ((string * string) option, string) result
(** The presenter's connected microphone and its own private return line. *)

val payload : preparation -> Radio_store_signal.payload

val remaining_minutes : Radio_store_clock.context -> int
(** Remaining whole seconds rounded up to minutes. *)

val publish :
  Radio_store_database.writing -> Radio_store_clock.context -> current:bool -> outputs:string list ->
  returns:(string -> string option) -> (bool, string) result
(** Record the preparation, opening and closing that fall due now, and the
    programmes that this tick ended.
    Even a late first tick preserves the opening alongside the closing.
    [current] means the last configuration loaded successfully.
    A true result wakes the sender only after the transaction commits. *)

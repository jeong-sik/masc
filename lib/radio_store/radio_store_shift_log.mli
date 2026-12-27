(** Starts and coverage of a completed assignment. A sound already on
    air when the slot began can cover time without adding a start. *)

type t

val read : Radio_store_database.t -> Radio_store_shift_cut.t -> (t, string) result
val has_line : t -> string -> bool
val returned : t -> host:string -> after:float -> question:string -> (float * string) option
val fields : t -> observed:bool -> Radio_store_fields.fields

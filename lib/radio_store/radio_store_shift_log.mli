(** Starts and coverage of a completed assignment. A sound already on
    air when the slot began can cover time without adding a start. *)

type t

val read : Radio_store_database.t -> Radio_store_shift_cut.t -> (t, string) result
val has_line : t -> string -> bool
val returned : t -> host:string -> after:float -> question:string -> (float * string) option

val songs :
  Radio_store_database.t -> channel:string -> start:int -> past:int -> (Yojson.Safe.t list, string) result
(** What the channel played in these hours, under the names it aired with.
    The counts in [fields] stop where one presenter's turn does. A song the
    team chose can have played before that turn, so this list goes by the hours. *)

val fields : t -> observed:bool -> Radio_store_fields.fields

(** How often listeners pressed each button during a programme. *)

type kind =
  | Enjoy
  | Music
  | Talk

val kinds : kind list
val kind_to_string : kind -> string

val add : Radio_store_database.writing -> channel:string -> start:int -> kind -> (unit, string) result
(** [start] is when the programme started, in whole seconds. *)

val count : Radio_store_database.t -> channel:string -> start:int -> kind -> (int, string) result

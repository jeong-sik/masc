(** Numbers in the text of a public page. *)

val read : least:int -> most:int -> string -> int option
(** Between so many decimal digits, and nothing else. *)

val tenths : string -> int option
(** ["7"] and ["25.3"]: at most two digits, and one behind the point. *)

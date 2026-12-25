(** Numbers in the text of a public page. *)

val are : least:int -> most:int -> string -> bool
(** Whether the text is that many decimal digits, and nothing else. *)

val read : least:int -> most:int -> string -> int option
(** The number, if they {!are}. *)

val tenths : string -> int option
(** ["7"] and ["25.3"]: at most two digits, and one behind the point. *)

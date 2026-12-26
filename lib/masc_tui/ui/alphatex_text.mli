(** The characters alphaTex is written in. *)

val is_space : char -> bool
val is_digit : char -> bool
val is_letter : char -> bool

val is_number : string -> bool
(** Digits only, and at least one. *)

val words : string -> string list
(** What whitespace keeps apart, with no empty word. *)

val stop_of : (char -> bool) -> string -> int -> int
(** [stop_of accepts text index] is where the run of accepted characters from
    [index] ends. *)

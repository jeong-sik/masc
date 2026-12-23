(** What is chosen in a list that is open, kept by what tells it apart and never by
    its number: when the settings are read again the same thing is still chosen, or
    nothing is. *)

val index : ('item -> 'key) -> 'key option -> 'item list -> int option
val item : ('item -> 'key) -> 'key option -> 'item list -> 'item option
val first : ('item -> 'key) -> 'item list -> 'key option

val move : ('item -> 'key) -> int -> 'key option -> 'item list -> 'key option
(** Stops at both ends. With nothing chosen, down starts at the first and up at the
    last. *)

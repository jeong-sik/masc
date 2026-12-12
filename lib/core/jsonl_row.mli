(** Physical rows shared by line readers and writers that maintain a fact. *)
val whitespace : char -> bool
val has_data : string -> bool

val require_single : string -> unit
(** Check the serialized bytes before adding the final newline. Raises
    [Invalid_argument] on a blank row or a literal line break. *)

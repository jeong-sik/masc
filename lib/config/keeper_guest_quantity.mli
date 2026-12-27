(** Numbers as written in guest configuration. *)

val decimal_digits : string -> int option
(** A nonempty run of decimal digits that fits in an int. *)

val mebibytes_of_string : string -> (int, string) result
(** A positive whole number with an m or g suffix in either case.
    Check the target runtime's range separately. *)

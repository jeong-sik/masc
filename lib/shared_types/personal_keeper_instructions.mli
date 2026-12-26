(** Explicit instructions for a personal Keeper. Omitting the field selects
    the default. A blank field in an HTTP request is an error. *)
type t

type error =
  | Blank
  | Too_long of { bytes : int }

val max_bytes : int
val of_string : string -> (t, error) result
val to_string : t -> string
(** Return the exact input, including indentation and line breaks. *)

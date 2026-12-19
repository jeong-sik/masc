(** [places.toml] read and written under its lock, as a private file.

    A missing file is no places. A file that does not parse is not written:
    a new list written over it would drop what the operator typed by hand.
    The operator fixes the file. *)

type error =
  | Rejected of Operator_context_places.error
  | Store_failed of { path : string; detail : string }

val error_to_string : error -> string
(** For the operator's screen and the log. [Rejected (Not_toml _)] includes
    the parser's words. *)

val list : path:string -> (Operator_context_places.place list, error) result
(** Read again on every call. *)

val save : path:string -> Operator_context_places.place -> (bool, error) result
(** Writes the list with this place in it and answers whether it replaced a
    place of the same name. *)

val delete : path:string -> name:string -> (bool, error) result
(** Writes the list without that place and answers whether it was there. A
    name that is not there writes nothing. *)

(** [places.toml], read again on every call and replaced whole on a save
    ({!Operator_context_private_file}).

    A missing file is no places. A file that does not parse is not written:
    a new list written over it would drop what the operator typed by hand.
    The operator fixes the file. *)

type error =
  | Rejected of Operator_context_places.error
  | Store_failed of { path : string; detail : string }

val error_to_string : error -> string
(** Fit for the log: it names keys and entries, never a value. The parser's
    own words in [Not_toml], which can quote a coordinate, are left out; only
    the operator's screen reads them from the error itself. *)

val list : path:string -> (Operator_context_places.place list, error) result
(** A plain read: it creates nothing and leaves a hand-made file's mode as
    it is. *)

val save : path:string -> Operator_context_places.place -> (bool, error) result
(** Writes the list with this place in it and answers whether it replaced a
    place of the same name. *)

val delete : path:string -> name:string -> (bool, error) result
(** Writes the list without that place and answers whether it was there. A
    name that is not there writes nothing. *)

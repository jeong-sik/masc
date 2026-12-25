(* This module checks the names that people give to what they make in the
   authorization log. *)

(** A name that a person gave and that is shown to people: of a permission set
    or of a PAT. Not empty, without spaces at either end, and without ASCII
    control characters. *)

type t

type error =
  | Empty
  | Untrimmed  (** It starts or ends with white space. *)
  | Control_character of { index : int }

val error_to_string : error -> string
val of_string : string -> (t, error) result
val to_string : t -> string
val equal : t -> t -> bool

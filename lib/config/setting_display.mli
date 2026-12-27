(** What an operator surface shows for a runtime setting: its value, or why there
    is none to show. The settings screen reads the constructor; a surface that
    prints text reads {!to_string}. *)

type t =
  | Bool of bool
  | Int of int
  | Float of float
  | Text of string
  | Withheld  (** Set to a value that must not be shown. *)
  | Unset
  | Derived  (** Left unset: the server works it out from other settings. *)
  | Provider_default
      (** Left unset: the selected runtime keeps its provider's default. *)

val to_string : t -> string

val float_to_string : float -> string
(** A float with enough digits to recover the same value. The [%g] spelling is
    kept when it already does. *)

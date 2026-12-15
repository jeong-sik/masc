(** Numeric Task identities used by allocation and the final Goal index
    check. Parsing trims the id and reserves aliases of the same number. *)
type t = Number of int | Unnumbered | Out_of_range
val parse : string -> t

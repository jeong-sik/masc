(** String sets and maps shared across modules. *)

module StringSet : Set.S with type elt = string

module StringMap : Map.S with type key = string

val mem_of_list : string list -> string -> bool
(** Whether a name is in the list. Apply it to the list once and ask the result
    for each name: the list is read when it is given, not at each question. *)

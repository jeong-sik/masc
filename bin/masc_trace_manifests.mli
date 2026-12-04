type matches =
  { rows : (string * Yojson.Safe.t) list
  ; complete : bool
  }

(** Matching rows with their physical filenames in rotation order. A malformed
    row marks the result incomplete. An unreadable or replaced segment fails
    the inventory and no matched rows are returned. *)
val read :
  dir:string -> matches:(Yojson.Safe.t -> bool) -> warn:(path:string -> string -> unit) ->
  (matches, string) result

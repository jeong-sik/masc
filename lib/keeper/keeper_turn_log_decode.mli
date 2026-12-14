(** The same validation for full turn-log rows and for comparisons which
    retain only the kind of a row. The input excludes the line break. *)
type undecodable =
  | Not_json
  | Malformed of Keeper_memory_os_types.wire_error

val row : string -> (Keeper_turn_log.line, undecodable) result

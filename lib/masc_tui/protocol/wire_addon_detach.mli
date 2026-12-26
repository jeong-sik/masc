(** What the server did with the declaration file when it detached this instance. *)
type outcome =
  | Removed of string
  | Not_declared
  | Absent
  | Already_detached
  | Another_instance

val decode : instance_id:string -> Yojson.Safe.t -> (outcome, string) result

type file_outcome = Durable | Unconfirmed

val remove_body : Masc_tui_core.Nav.addon_file -> Yojson.Safe.t
val decode_removal :
  Masc_tui_core.Nav.addon_file -> Yojson.Safe.t -> (file_outcome, string) result

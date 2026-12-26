(** What the server did with the declaration file when it detached this instance. *)
type outcome =
  | Removed of string
  | Not_declared
  | Absent
  | Already_detached
  | Another_instance

val decode : instance_id:string -> Yojson.Safe.t -> (outcome, string) result

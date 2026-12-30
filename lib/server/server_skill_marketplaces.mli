(** The admin Skill marketplace editor. A save checks the observed revision,
    edits only its table-array entry, and publishes through the runtime's
    normal commit path. *)

val inventory : base_path:string -> (Yojson.Safe.t, string) result
val inspect : string -> (Yojson.Safe.t, string) result

type error = Conflict | Invalid of string
type change
val decode : string -> (change, string) result
val id : change -> string
val commit :
  base_path:string -> change ->
  (Runtime_config_projection.config_commit_receipt * Skill_marketplace.selection list, error) result

val saved :
  Runtime_config_projection.config_commit_receipt ->
  Skill_marketplace.selection list ->
  (Server_skill_snapshot_runtime.commit_application, Server_skill_snapshot_runtime.error) result ->
  Yojson.Safe.t

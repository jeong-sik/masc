(** Content-free operator inspection. No supervisor is started and an
    absent journal stays absent. The caller owns Keeper authorization. *)
val read :
  config:Workspace.config -> name:Keeper_id.Keeper_name.t ->
  view:Keeper_fork_report.view -> before:int64 option -> limit:int ->
  (Yojson.Safe.t, Keeper_fork_store.error) result

val evidence : string -> Keeper_fork_report.evidence
(** Bounded read of the selected Keeper's turn log. Ignore every torn final
    line, including a decodable one that has not been terminated. *)

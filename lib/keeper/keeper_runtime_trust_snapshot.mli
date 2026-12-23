val snapshot_json :
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta -> Yojson.Safe.t

val fleet_readers :
  profile_snapshot:Keeper_types_profile.keeper_profile_snapshot ->
  config:Workspace.config ->
  (meta:Keeper_meta_contract.keeper_meta -> Yojson.Safe.t) *
  (keeper_name:string -> Keeper_status_bridge.approval_queue_attention)
(** The compact trust reader and the row attention reader of one fleet
    projection. They share one read of the pending store, and the rows share
    one read of the approval audit. A new projection reads both anew. The
    trust reader raises when a store it needs cannot be read. *)

val latest_decision_result :
  config:Workspace.config -> keeper_name:string ->
  (Yojson.Safe.t option, Keeper_memory_recall_exn_class.t) result
(** The newest JSON object row within the last
    [Keeper_row_facts.decision_window_lines] lines and
    [Keeper_row_facts.decision_window_bytes] bytes of the Keeper's decision
    record, read from the file. [Ok None] when the window holds no such row
    or there is no file ([ENOENT]); an [Error] when the file could not be
    read. A row passed over (not JSON, or not an object) is reported as a
    read drop. *)

val latest_decision_json :
  config:Workspace.config -> keeper_name:string -> Yojson.Safe.t option
(** The decision row the trust snapshot shows: {!latest_decision_result}
    through the row kept in memory ([Keeper_row_facts.newest_decision]). In
    the process that writes the record the file is read once and the
    record's writer moves the kept row after that; any other process reads
    the file every time. A read that fails is reported and answers [None],
    and nothing is kept. *)

module For_testing : sig


  val snapshot_json_inner_with_pending_reader :
    read_pending:
      (base_path:string ->
      (Yojson.Safe.t list, Keeper_approval_queue_result.storage_error) result) ->
    config:Workspace.config ->
    meta:Keeper_meta_contract.keeper_meta ->
    Yojson.Safe.t
end

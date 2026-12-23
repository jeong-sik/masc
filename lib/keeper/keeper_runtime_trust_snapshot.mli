val cache_identity :
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta -> string
(** Capture the registration, trace, turn, live blocker and receipt actions once.
    An offline read has a distinct identity. A caller
    may add its own source revisions to this cache key. *)

type status_observation = private
  { reading : Keeper_status_bridge.runtime_reading
  ; attention_fields : (string * Yojson.Safe.t) list
  ; runtime : Yojson.Safe.t
  ; trust : Yojson.Safe.t
  }

(** Read status, approvals and trust together. The detailed status
    endpoint renders these projections from one uncached observation. *)
val observe_status :
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta -> status_observation

val snapshot_json :
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta -> Yojson.Safe.t

val summary_json :
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta -> Yojson.Safe.t

type summary_source = private {
  read_summary : unit -> Dashboard_projection_read.observation;
  read_runtime : unit -> Keeper_status_bridge.runtime_reading;
  observed_identity : unit -> string;
}
(** One request, one Keeper. The summary and the rest of this row share
    one immutable sample of the receipt and registration. On a cache
    hit the caller can read the runtime without loading the heavy stores. *)

val summary_source :
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta -> summary_source

val fleet_sources :
  keeper_names:string list ->
  read_policy:Dashboard_projection_read.t ->
  profile_snapshot:Keeper_types_profile.keeper_profile_snapshot ->
  config:Workspace.config ->
  (meta:Keeper_meta_contract.keeper_meta -> summary_source) *
  (keeper_name:string -> Keeper_status_bridge.approval_queue_attention)

val summary_observation :
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta ->
  Dashboard_projection_read.observation
(** One actual uncached summary read. Pending approval and tool index failures
    remain typed [Partial] beside the readable trust fields; other read
    exceptions propagate. Display-only causal ages create no timer. *)

val fleet_readers :
  keeper_names:string list ->
  read_policy:Dashboard_projection_read.t ->
  profile_snapshot:Keeper_types_profile.keeper_profile_snapshot ->
  config:Workspace.config ->
  (meta:Keeper_meta_contract.keeper_meta -> Dashboard_projection_read.observation) *
  (keeper_name:string -> Keeper_status_bridge.approval_queue_attention)
(** A trust reader and a row attention reader for one fleet projection. They
    share the first pending-store observation. Current rows also share the
    approval audit index. The tool ledger is read once on demand for the
    requested [keeper_names]. A new projection observes the stores anew. *)

val latest_activity :
  config:Workspace.config -> keeper_name:string -> (float * int option) option
(** Time of the latest turn or tool call recorded by this Keeper.
    Only a turn can supply a Keeper turn ID. Shares the read that supplies
    {!latest_decision_json}. *)

val latest_decision_result :
  config:Workspace.config -> keeper_name:string ->
  (Yojson.Safe.t option, Keeper_memory_recall_exn_class.t) result
(** The newest turn decision within the last
    [Keeper_row_facts.decision_window_lines] lines and
    [Keeper_row_facts.decision_window_bytes] bytes of the Keeper's decision
    record, read from the file. [Ok None] when the window holds no such row
    or there is no file ([ENOENT]); an [Error] when the file could not be
    read. A row passed over (not JSON, or not an object) is reported as a
    read drop. Other event kinds do not represent completed turns and are skipped. *)

val latest_decision_json :
  config:Workspace.config -> keeper_name:string -> Yojson.Safe.t option
(** The decision row the trust snapshot shows: {!latest_decision_result}
    through the row kept in memory ([Keeper_row_facts.newest_decision]). In
    the process that writes the record the file is read once and the
    record's writer moves the kept row after that; any other process reads
    the file every time. A read that fails is reported and answers [None],
    and nothing is kept. *)

(** Trust fields for a row built without reading the Keeper, such as the
    dashboard row shown when a Keeper's row could not be built. The row needs
    attention. No receipt was read, so [operator_disposition] and
    [operator_disposition_reason] are [null]. The fields are the ones every
    trust projection writes, from the same serializer. *)
val unread_keeper_json :
  disposition:Keeper_trust_disposition.t ->
  disposition_reason:Keeper_runtime_trust_snapshot_core.disposition_reason ->
  attention_reason:Keeper_runtime_trust_snapshot_core.attention_reason ->
  next_human_action:string ->
  Yojson.Safe.t

module For_testing : sig


  val snapshot_json_inner_with_pending_reader :
    read_pending:
      (base_path:string ->
      (Yojson.Safe.t list, Keeper_approval_queue_result.storage_error) result) ->
    config:Workspace.config ->
    meta:Keeper_meta_contract.keeper_meta ->
    Yojson.Safe.t
end

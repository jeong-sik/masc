val json_string : string -> Yojson.Safe.t -> string option
val composite_execution_receipt_json :
  config:Workspace.config ->
  keeper_name:string -> [> `Assoc of (string * Yojson.Safe.t) list ]

(** One observation of the latest receipt and its verified operator decision. *)
type execution

val observe_execution : config:Workspace.config -> keeper_name:string -> execution
val execution_json : execution -> Yojson.Safe.t
val keeper_activation_readiness_json :
  Keeper_meta_contract.keeper_meta -> Yojson.Safe.t
val composite_execution_blocked : Yojson.Safe.t -> bool

(** The closed set of [runtime_attention.state] wire values. The registry
    judgment ({!composite_runtime_attention}) yields the first five; the
    offline fallback for a keeper without a registry entry yields
    [Attention_paused] or [Attention_offline]. *)
type runtime_attention_state =
  | Attention_blocked
  | Attention_stop_requested
  | Attention_idle_stale
  | Attention_stale
  | Attention_ok
  | Attention_paused
  | Attention_offline

val runtime_attention_state_to_wire : runtime_attention_state -> string

type response = Keeper_state_machine_laws.Advice.response =
  | Inspect_effect
  | Inspect_setup
  | Inspect_operator_action
  | Inspect_stop
  | Inspect_idle
  | Inspect_stall
  | Inspect_mismatch
  | No_response

type blocker_source =
  | Registry_failure
  | Execution_receipt
  | Turn_decision
  | Turn_evidence of Keeper_status_bridge.turn_problem
  | Runtime_fault of Keeper_status_bridge.runtime_blocker_class

type pending_window = private {
  idle_since : float;
  stale_after_s : float;
}

type composite_runtime_attention = private {
  cra_is_live : bool;
  cra_fiber_stop_requested : bool;
  cra_pending_window : pending_window option;
  cra_blocker_source : blocker_source option;
  cra_execution_current : bool;
  cra_stale_execution_receipt : bool;
  cra_live_turn_started_at : float option;
  cra_live_turn_last_progress_at : float option;
  cra_needs_attention : bool;
  cra_reason : string option;
  cra_state : runtime_attention_state;
  cra_response : response;
}
val composite_runtime_attention :
  config:Workspace.config ->
  entry:Keeper_registry.registry_entry ->
  snapshot:Keeper_composite_observer.snapshot ->
  execution:execution -> composite_runtime_attention
val composite_runtime_attention_json :
  composite_runtime_attention ->
  snapshot:Yojson.Safe.t -> [> `Assoc of (string * Yojson.Safe.t) list ]

val current_task_id_opt : Keeper_meta_contract.keeper_meta -> string option
val runtime_observability_contract_json :
  Keeper_meta_contract.keeper_meta -> Yojson.Safe.t
(** Operator-facing runtime contract with sandbox backend details included. *)

val runtime_observability_contract_json_from_fields :
  keeper_name:string ->
  ?trace_id:string ->
  ?session_id:string ->
  ?keeper_turn_id:int ->
  ?task_id:string ->
  ?goal_ids:string list ->
  ?sandbox_profile:string ->
  ?sandbox_root:string ->
  ?sandbox_roots:string list ->
  ?network_mode:Keeper_types_profile_sandbox.network_mode ->
  ?runtime_profile:string ->
  unit ->
  Yojson.Safe.t
(** Build an operator-facing runtime contract projection from turn-context
    fields, including sandbox backend details for status, receipts, and
    debugging. *)

val action_radius_json :
  tool_name:string ->
  input:Yojson.Safe.t ->
  duration_ms:float ->
  ?error:string ->
  ?sandbox_target:string ->
  ?endpoint:string ->
  ?path_params:string list ->
  unit ->
  Yojson.Safe.t
(** [action_radius_json] states what a call reached: tool, action, target,
    and observed paths. [endpoint] is the other endpoint the call requested,
    supplied by the caller and recorded as a bounded, redacted preview. The
    input may have an unrelated [endpoint] field for another tool.
    The radius carries no outcome of its own. The enclosing row's
    typed outcome ([disposition]/[wire_outcome], a receipt's [outcome]) is the
    only verdict, so the two cannot disagree. [error] is the failure preview
    the producer attached to a failed call.

    [observed_paths] are the non-blank string values of [input]'s top-level
    keys named in [path_params] — by default the params [tool_name]'s
    embedded definition declares [role = "path"]
    ({!Tool_definition_embedded.path_params}). A caller that builds [input]
    itself for a name without a definition passes the keys it knows are
    paths. No key is read as a path for its spelling (#49742). *)

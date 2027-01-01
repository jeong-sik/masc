(** Projection of {!Reasoning_replay_laws} verdicts into the Keeper
    [runtime-lens] response.

    Re-evaluates the saved canonical checkpoint against the resolved runtime's
    {!Llm_provider.Reasoning_dialect} and {!Runtime_thinking_seed} using the
    authoritative
    {!Llm_provider.Reasoning_history_projection.validate_replay_continuity_for_provider_config}
    gate and the Rocq-extracted laws in {!Reasoning_replay_laws}. Because the
    projection operates on the saved checkpoint rather than archived per-request
    wire inputs (and derives [tools_present] from [checkpoint.tools <> []]
    rather than per-request [tool_choice] suppression), every response carries
    explicit [evaluation_scope = Checkpoint_recomputed] and
    [tools_present_source] metadata. Carries no reasoning content text — only
    closed law labels, message indices, and aggregate counts. *)

type status =
  | Admitted
  | Admitted_with_exclusions
  | Refused
  | Not_applicable
  | Unavailable

type unavailable_reason =
  | Official_client_owned
  | Trace_not_owned
  | Runtime_unresolved
  | Runtime_not_found
  | Invalid_reasoning_target
  | Checkpoint_absent
  | Checkpoint_unreadable
  | Checkpoint_turn_mismatch

type refusal_kind =
  | Invalid_control_lowering
  | Invalid_reasoning_source
  | Reasoning_source_on_non_assistant
  | Invalid_response_replay
  | Unbound_reasoning_artifact
  | Incompatible_reasoning_artifact
  | Required_reasoning_unreadable
  | Invalid_reasoning_artifact_role
  | Unsupported_reasoning_block

(** Honest declaration of how this verdict was produced. *)
type evaluation_scope =
  | Checkpoint_recomputed
      (** Re-evaluated from the saved canonical checkpoint against the resolved
          runtime configuration rather than replaying archived wire inputs. *)

(** Honest declaration of where the [tools_present] boolean came from. *)
type tools_present_source =
  | Checkpoint_tools
      (** Derived from [checkpoint.tools <> []] rather than per-request
          [tool_choice] suppression. *)

type message_verdict =
  { message_index : int
  ; position : Reasoning_replay_laws.position
  ; has_tool_call : bool
  ; admission : Llm_provider.Types.Reasoning_source.t Reasoning_replay_laws.admission
  ; projection : Llm_provider.Types.Reasoning_source.t Reasoning_replay_laws.projection
  ; admitted : bool
  }

type counts =
  { admit_compatible : int
  ; admit_excluded : int
  ; refuse_unbound : int
  ; refuse_invalid_source : int
  ; refuse_incompatible : int
  ; refuse_required : int
  ; replay_reasoning : int
  ; strip_opaque_text : int
  ; drop_by_policy : int
  ; drop_incompatible : int
  ; drop_missing_source : int
  ; drop_invalid_source : int
  }

type verdict =
  { status : status
  ; reason : unavailable_reason option
  ; refusal_kind : refusal_kind option
  ; evaluation_scope : evaluation_scope
  ; tools_present_source : tools_present_source option
  ; caller_excluded : bool
  ; runtime_id : string option
  ; policy : Reasoning_replay_laws.replay_policy option
  ; effective_policy : Reasoning_replay_laws.replay_policy option
  ; obligation : Reasoning_replay_laws.replay_obligation option
  ; source_change_policy : Reasoning_replay_laws.source_change_policy option
  ; boundary : Reasoning_replay_laws.boundary option
  ; admitted : bool option
  ; reasoning_message_count : int
  ; counts : counts
  ; message_verdicts : message_verdict list
  }

val status_to_string : status -> string
val unavailable_reason_to_string : unavailable_reason -> string
val refusal_kind_to_string : refusal_kind -> string
val evaluation_scope_to_string : evaluation_scope -> string
val tools_present_source_to_string : tools_present_source -> string
val policy_to_string : Reasoning_replay_laws.replay_policy -> string
val obligation_to_string : Reasoning_replay_laws.replay_obligation -> string
val position_to_string : Reasoning_replay_laws.position -> string
val boundary_to_string : Reasoning_replay_laws.boundary -> string
val source_change_policy_to_string : Reasoning_replay_laws.source_change_policy -> string
val admission_to_string : 'a Reasoning_replay_laws.admission -> string
val projection_to_string : 'a Reasoning_replay_laws.projection -> string

val empty_counts : counts

val evaluate_messages :
  ?source_change_policy:Reasoning_replay_laws.source_change_policy ->
  ?boundary:Reasoning_replay_laws.boundary ->
  ?tools_present:bool ->
  runtime_id:string ->
  provider_config:Llm_provider.Provider_config.t ->
  Agent_core.Types.message list ->
  verdict
(** Pure evaluation of checkpoint/history [messages] under the authoritative
    {!Llm_provider.Reasoning_history_projection.validate_replay_continuity_for_provider_config}
    gate and Rocq-extracted {!Reasoning_replay_laws} continuity and projection
    laws for [provider_config]. Defaults match MASC runtime dispatch
    ([Exclude_unselected], [Provider_dispatch], [tools_present = false]). *)

val checkpoint_matches_selected_turn :
  runtime_id:string ->
  ?turn_id:int ->
  ?selected_turn_id:int ->
  ?unfiltered_latest_turn_id:int ->
  active_trace_matches:bool ->
  meta_opt:Keeper_meta_contract.keeper_meta option ->
  scan:Server_dashboard_http_keeper_runtime_manifest_scan.runtime_manifest_scan ->
  checkpoint_turn_count:int ->
  checkpoint_agent_name:string ->
  unit ->
  bool
(** Require positive evidence linking the saved canonical checkpoint
    ([checkpoint_turn_count], [checkpoint_agent_name]) to the selected turn
    and resolved [runtime_id]. On active traces, compares the selected turn
    against [meta.runtime.last_turn_id] (the Owner-allocated turn id, not
    [usage.total_turns]). On non-active/archived traces, requires an
    unfiltered [unfiltered_latest_turn_id] match rather than trusting a
    [?turn_id=]-filtered scan. Missing/zero turn evidence, future turns,
    older turns, absent manifest rows for an explicit [turn_id], or runtime
    mismatch return [false]. *)

val read :
  config:Workspace.config ->
  keeper_name:string ->
  trace_id:string ->
  ?turn_id:int ->
  ?selected_turn_id:int ->
  ?full_scan:Server_dashboard_http_keeper_runtime_manifest_scan.runtime_manifest_scan ->
  scan:Server_dashboard_http_keeper_runtime_manifest_scan.runtime_manifest_scan ->
  unit ->
  verdict
(** Verify [trace_id] belongs to [keeper_name], resolve the turn's runtime
    (including its {!Runtime_thinking_seed} [preserve_thinking] config) and
    canonical checkpoint, require positive evidence matching the checkpoint to
    the selected turn, and project its {!Reasoning_replay_laws} verdict.
    Returns [Unavailable] or [Not_applicable] cleanly when no verdict applies. *)

val to_json : verdict -> Yojson.Safe.t

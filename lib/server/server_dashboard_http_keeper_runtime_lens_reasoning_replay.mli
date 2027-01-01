(** Projection of {!Reasoning_replay_laws} verdicts into the Keeper
    [runtime-lens] response.

    Evaluates stored checkpoint messages against the resolved runtime's
    {!Llm_provider.Reasoning_dialect} using the Rocq-extracted laws in
    {!Reasoning_replay_laws}. Carries no reasoning content text — only closed
    law labels, message indices, and aggregate counts. *)

type status =
  | Admitted
  | Admitted_with_exclusions
  | Refused
  | Not_applicable
  | Unavailable

type unavailable_reason =
  | Official_client_owned
  | Runtime_unresolved
  | Runtime_not_found
  | Invalid_reasoning_target
  | Checkpoint_absent
  | Checkpoint_unreadable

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
(** Pure evaluation of checkpoint/history [messages] under the Rocq-extracted
    {!Reasoning_replay_laws} continuity and projection laws for
    [provider_config]. Defaults match MASC runtime dispatch
    ([Exclude_unselected], [Provider_dispatch], [tools_present = false]). *)

val read :
  config:Workspace.config ->
  keeper_name:string ->
  trace_id:string ->
  scan:Server_dashboard_http_keeper_runtime_manifest_scan.runtime_manifest_scan ->
  verdict
(** Resolve the turn's runtime and canonical checkpoint for [trace_id] and
    project its {!Reasoning_replay_laws} verdict. Returns [Unavailable] or
    [Not_applicable] cleanly when no verdict applies. *)

val to_json : verdict -> Yojson.Safe.t

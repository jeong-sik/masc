(** What a lane candidate has to pass before masc sends it the turn.

    Every refusal here is made before the candidate's client or provider sees
    a request, so the walk may go on to the next candidate. *)

type output_contract = Provider_default | Tool_verdict
(** [Tool_verdict] leaves final prose unconstrained: API response_format is
    cleared and official clients use their ordinary tool-call channel. It does
    not suppress arbitrary provider transforms or validate tool arguments; the
    caller owns the typed verdict protocol. *)

(** What the turn asks of every candidate. *)
type turn =
  { keeper_name : string
  ; base_path : string
  ; walk_owner : Keeper_walk_owner.walk_owner
  ; input_source : Keeper_request_source.t
  ; output_contract : output_contract
  ; tool_requirement : Keeper_required_tools.t
  ; required_native_posture : Runtime_native_tools.posture option
  ; continuation_runtime_id : string option
        (** The only runtime that can resume the turn's official client session. *)
  ; binds_request_owner : bool
        (** The request names the runtime that runs it, which a turn that
            resumes a native execution already has. *)
  ; native_bound : bool
  ; caller_lane : Standalone_lane.caller_lane
  ; provider_config_transform :
      (Llm_provider.Provider_config.t ->
       (Llm_provider.Provider_config.t, Agent_core.Error.t) result)
        option
  ; checkpoint_messages : Agent_core.Types.message list
  ; initial_messages : Agent_core.Types.message list
  ; goal_blocks : Agent_core.Types.content_block list
  }

(** The tools a candidate is given, chosen for what its model can read. *)
type surface =
  { accepts_image_input : bool
  ; tools : Agent_core.Tool.t list  (** Every tool the turn can run. *)
  ; agent_core_tools : Agent_core.Tool.t list
        (** What an Agent Core request carries. Tools behind the listing are
            left out. *)
  ; loading_plan : Keeper_official_client_host.loading_plan
  ; has_loader : bool  (** The model can load a tool that the request left out. *)
  }

val surface :
  masc_tools_enabled:bool ->
  ?project:Keeper_tools_agent_core.model_tool_projection ->
  ?agent_ref:Agent_core.Agent.t option ref ->
  tools:Agent_core.Tool.t list ->
  agent_core_tools:Agent_core.Tool.t list ->
  loading_plan:Keeper_official_client_host.loading_plan ->
  Runtime_instance.t ->
  surface
(** [project] chooses the tools for the runtime. Without it the caller's own
    lists stand, with whatever [agent_ref]'s agent has loaded since. *)

val tools_enabled : Runtime_instance.t -> bool
(** Whether the runtime's client is handed tools at all. *)

val check :
  turn ->
  allow_fallback:bool ->
  native_runtime:string option ->
  surface ->
  Runtime_instance.t ->
  (unit, Agent_core.Error.t) result
(** Whether the candidate may take the turn: a verifier reads the submitted
    media, a native or official session goes on only where it began, and a turn
    that needs tools gets them. [native_runtime] is the runtime of the native
    execution this attempt resumes. *)

val account_request : turn -> Runtime_instance.t -> Runtime_account_access.request
(** Who asks for the account of the runtime. *)

val provider_config :
  ?grant:Runtime_account_access.grant ->
  turn ->
  Runtime_instance.t ->
  Runtime_account_access.api_sealed ->
  (Llm_provider.Provider_config.t, Agent_core.Error.t) result
(** The request settings of an API candidate, on the account the walk may use.
    Refuses settings that cannot carry the turn's tools or have no credential. *)

val continuation :
  continuation_runtime_id:string option ->
  attempt_runtime_id:string ->
  checkpoint_owner:Runtime_execution.checkpoint_owner ->
  (unit, Agent_core.Error.t) result
(** Whether a candidate may take an official-client Gate or checkpoint
    continuation: another runtime than the continuation's is refused with
    {!Keeper_official_client_session_refusal.Continuation_on_other_runtime},
    which the walk moves past (#38402). *)

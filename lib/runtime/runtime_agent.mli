(** Runtime_agent — config, build, and run entry points
    for Agent Core execution.

    Coordinates {!Runtime_agent_context} and
    {!Runtime_agent_checkpoint}. External callers reach
    the run/config entry points via [Runtime_agent.X].

    All model-selection and runtime logic lives in
    {!Runtime_observation} and {!Keeper_turn_driver}.

    Internal helpers stay private at this boundary
    ([build_checkpoint],
    [partial_response_of_stop]). *)

(** {1 Stop reason} *)

type stop_reason = Runtime_agent_context.stop_reason =
  | Completed of { provider_turn_ordinal : int }
  | Yielded_to_durable_stimulus of { turns_used : int; provider_turn_ordinal : int }
  | Rolled_over of
      { turns_used : int
      ; provider_turn_ordinal : int
      ; peak_tokens : int
      ; input_limit : int
      }
  | InputRequired of {
      turns_used : int;
      request : Agent_core.Error.input_required;
    }

type cooperative_yield_reason =
  | Durable_stimulus_waiting
  | Terminal_tool_completed
  | Input_limit_passed of { peak_tokens : int; input_limit : int }
      (** The provider counted [peak_tokens] for the request it had just
          answered, past the binding's [input_limit]. The run stops at this
          boundary as {!Rolled_over} (RFC
          turn-rolls-over-when-one-turn-overflows-the-window, R3). *)

val final_provider_turn_ordinal : stop_reason -> int option
(** The producer's exact ordinal for completed/yielded outcomes. [None] only
    for [InputRequired], which does not claim a completed provider response.
    This never derives an ordinal from runtime-specific turn counts. *)

type cooperative_yield_decision =
  | Continue
  | Yield of cooperative_yield_reason

type cooperative_yield_probe =
  Agent_core.Agent.Advanced.tool_boundary ->
  (cooperative_yield_decision, Agent_core.Error.t) result
(** Every completed/yielded outcome carries the exact provider turn ordinal
    supplied by its producer, independently of runtime-specific turn counts.
    [InputRequired] carries no completion ordinal.

    Why this single Agent Core call yielded control. [Completed] is the
    model's success path.
    [Yielded_to_durable_stimulus] fires after at least one provider turn when
    another durable event is waiting behind the event currently leased by the
    cycle.
    [Rolled_over] fires at a tool boundary when the request the provider had
    just answered passed the binding's input limit; nothing is waiting, and
    the next turn takes the work up.
    Repeat-related variants carry an explicit runtime/host stop. Equality of
    tool inputs, receipts or assistant text does not establish absence of world
    progress and is not itself a Keeper stop condition.
    [InputRequired] means Agent Core returned a typed elicitation request whose
    question and checkpoint must be surfaced without provider fallback. These
    typed non-completion stops persist checkpoints rather than claiming a
    completed deliverable: [InputRequired] resumes from later host input, while
    yield variants resume through later host-owned activity boundaries. *)

type classified_advanced_outcome =
  | Advanced_completed of Agent_core.Agent.Advanced.completed
  | Advanced_yielded of
      cooperative_yield_reason
      * Agent_core.Agent.Advanced.yielded
      * Agent_core.Types.api_response

val classify_advanced_outcome :
  yield_reason:cooperative_yield_reason option ->
  boundary_response:Agent_core.Types.api_response option ->
  Agent_core.Agent.Advanced.run_outcome ->
  (classified_advanced_outcome, Agent_core.Error.t) result
(** Pure projection of one Advanced run outcome. [Terminal_tool_completed]
    completes with its receipt's provider response: the run ended because a
    terminal-contract tool finished its effect (for example a connector
    post), which is a success, not an unsupported state. A cooperative yield
    must carry both its typed decision and the provider response captured at
    the boundary; a missing half is a typed internal error. *)

(** {1 Config} *)

type config = Runtime_agent_context.config = {
  name : string;
  provider_cfg : Llm_provider.Provider_config.t;
  model_id : string;
  system_prompt : string;
  tools : Agent_core.Tool.t list;
  deferred_tools : Agent_core.Tool.t list;
  stream_idle_timeout_s : float option;
  first_event_timeout_s : float option;
  body_timeout_s : float option;
  call_timeout_s : float option;
  admission_timeout_s : float option;
  permit_wait : Llm_provider.Provider_admission.permit_wait Atomic.t option;
  max_tokens : int option;
  temperature : float option;
  hooks : Agent_core.Hooks.hooks option;
  tool_approval : Agent_core.Hooks.tool_approval_callback option;
  event_bus : Agent_core.Event_bus.t option;
  session_id : string option;
  description : string option;
      (** Human-facing display text only. Runtime logic must not parse identity
          or capability policy out of this field. *)
  runtime_id : string option;
      (** Typed catalog identity used by runtime logic. [None] means the caller
          did not supply a catalog identity, so [name] is used. *)
  input_runtime : Runtime_instance.t option;
      (** Selected immutable model/execution input contract. [Some] pins media
          admission while composing it over the final [provider_cfg] capabilities;
          registry replacement cannot change this call. [None] preserves runtime-ID
          lookup and provider-only fallback for non-materialized callers. *)
  execution_actor : string option;
      (** Host-owned actor of tool invocations, independent of [name].
          Missing actor evidence stays unobserved. *)
  initial_messages : Agent_core.Types.message list;
  media_store : Agent_core.History.media_store;
      (** Holds the media of the agent's history; passed to every agent this
          config creates or resumes. Built by {!Tool_blob_media_store}. *)
  model_input_projection : Agent_core.Agent.model_input_projection option;
      (** With [Some], the projection owns the outgoing history selection and
          media resolution. {!build} and {!resume_from_checkpoint} validate its
          returned provider messages against the captured input capabilities
          before request measurement or dispatch. Canonical media may remain
          unsupported when the projection sends a supported reading instead.
          With [None], run entry points retain canonical-input validation. *)
  serialization_executor : Agent_core.Agent.serialization_executor option;
  pre_dispatch_serialization_observer :
    Agent_core.Agent.pre_dispatch_serialization_observer option;
  raw_trace : Agent_core.Raw_trace.t option;
  trace_link : (string * string) option;
  enable_thinking : bool option;
  preserve_thinking : bool option;
  checkpoint_sidecar : Yojson.Safe.t option;
  cache_system_prompt : bool;
  yield_on_tool : bool;
  context_injector : Agent_core.Hooks.context_injector option;
  context : Agent_core.Context.t option;
  top_p : float option;
  top_k : int option;
  min_p : float option;
  on_run_complete : (bool -> unit) option;
  checkpoint_sink : Agent_core.Agent.checkpoint_sink option;
  execution_store : Agent_core.Agent.execution_store option;
      (** Optional caller-owned durable scope for one selected native Agent
          API call. [None] leaves scope selection to Core, including ambient
          child execution; Core rejects an explicit store together with an
          ambient child scope. Use one store/directory per call, including
          checkpoint continuations; a cooperative yield terminates its scope.
          The host owns locator persistence, terminal disposition handling
          and checkpoint recovery. *)
}

val default_config :
  media_store:Agent_core.History.media_store ->
  name:string ->
  provider_cfg:Llm_provider.Provider_config.t ->
  system_prompt:string ->
  tools:Agent_core.Tool.t list ->
  config
(** Builds a {!config} populated with sensible defaults
    for every field except the four required ones.
    Caller mutates fields in place via record copy
    ([\{ cfg with ... \}]) before passing to {!build} or
    {!resume_from_checkpoint}. *)

(** {1 Run result} *)

type run_result = {
  response : Agent_core.Types.api_response;
  checkpoint : Agent_core.Checkpoint.t option;
  cooperative_boundary : Agent_core.Agent.Advanced.tool_boundary option;
  (** Present only for the SDK's returned cooperative yield, preserving its
      exact turn and checkpoint stage. The tool round and configured sink
      completed before this boundary; without a sink this is only in-memory
      evidence. This field does not establish durable publication, external
      effect reconciliation, or permission to restore older shared history.
      Official-client outcomes and input-required errors have no SDK witness. *)
  session_id : string;
  session_resumed : bool option;
  turns : int;
  trace_ref : Agent_core.Raw_trace.run_ref option;
  run_validation : Agent_core.Raw_trace.run_validation option;
  runtime_observation : Runtime_observation.runtime_observation option;
  stop_reason : stop_reason;
}

(** {1 Provider helpers} *)

val provider_caps_of_config :
  Llm_provider.Provider_config.t ->
  Llm_provider.Capabilities.capabilities
val provider_label : Llm_provider.Provider_config.t -> string

(** {1 Execution capture} *)

type execution_capture
(** One run's provider attempts. The run's transport opens an attempt for
    every request it receives and closes that attempt by its handle when the
    request returns or raises. A cancelled request (a body deadline, a
    cancelled turn) is only interrupted there; the run closes it when it
    ends: with the run's error, or as cancelled when the run completes or is
    cancelled. Every request therefore has exactly one terminal event.
    A caller that may abandon the run (a cancelled attempt fiber) keeps its
    own handle so it can still read the attempts the run made. *)

val execution_capture :
  ?keeper_name:string -> ?turn_id:int -> ?sample_turn:Runtime_observation.sample_turn ->
  config -> execution_capture
(** A fresh capture bound to [config]'s runtime identity. Use one per run. *)

val execution_progress : execution_capture -> string * int
(** The capture's observation ID and number of transport attempts opened. *)

val sample_http_counts :
  execution_capture -> Llm_provider.Http_request_observer.Dispatch_counts.snapshot option
(** Counts observed by native HTTP during the sampled turn's transport attempts.
    [None] when the capture was created without a sample turn. *)

type run_failure = private
  | Failed_before_dispatch of Agent_core.Error.t
      (** The run ended before any provider request entered its transport.
          No execution capture exists. *)
  | Failed_after_dispatch of
      { error : Agent_core.Error.t
      ; runtime_observation : Runtime_observation.runtime_observation
          (** The attempts the run made, with no selected model. *)
      }
(** Built only by {!run_failure_of_capture}, so a failure without a capture
    is representable only when the capture holds no attempt. *)

val run_failure_of_capture :
  execution_capture -> Agent_core.Error.t -> run_failure
(** Closes every interrupted attempt in [capture] with [error], then
    classifies [error] by whether [capture] holds an attempt. AGENT_CORE turns
    a body deadline into [error] after cancelling the request, so [error] is
    that request's terminal. *)

val run_failure_error : run_failure -> Agent_core.Error.t

(** {1 RFC-0265 — capability-driven proactive runtime reroute} *)

type 'target reroute_decision = private
  | No_reroute_needed
  | Reroute of { target : 'target; reason : string }
  | No_capable_runtime of { required : string list }
(** Outcome of the pre-dispatch modality decision. ['target] is what a [Reroute]
    names: a runtime id for the capability-level decision, an already-resolved
    [Runtime_instance.t] for the keeper-dispatch decision. The type is [private]: other
    modules match on these values but cannot build them, so every [Reroute] in
    the system came from a decision function in this module, which selects the
    target from a candidate set the assigned runtime was removed from. A reroute
    naming the runtime it reroutes away from therefore has no producer. *)

val decide_modality_reroute :
  assigned_caps:Llm_provider.Capabilities.capabilities ->
  required_modalities:string list ->
  candidates:(string * Llm_provider.Capabilities.capabilities) list ->
  string reroute_decision
(** Pure pre-dispatch reroute decision over capability records. Returns
    [No_reroute_needed] when [assigned_caps] already admit [required_modalities];
    [Reroute] naming the first [candidates] entry whose capabilities admit them
    (candidate order is the caller's responsibility);
    [No_capable_runtime] when none qualify, which the caller answers with the
    media degrade or the loud capability rejection. Does no I/O and does not
    consult provider liveness (deferred to RFC-0260), so two identical inputs
    decide identically. [candidates] is taken as given: this entry point does not
    know which runtime is assigned, so callers holding runtimes use
    [decide_modality_reroute_for_runtime_candidates] instead. *)

val content_blocks_for_run :
  initial_messages:Agent_core.Types.message list ->
  goal_blocks:Agent_core.Types.content_block list ->
  Agent_core.Types.content_block list
(** Active content blocks for a single Agent Core run: prior [initial_messages] plus
    the current goal blocks. Keeper reroute and the runtime capability floor use
    this same view so media retained in history cannot bypass pre-dispatch
    gating on a later text-only follow-up. *)

val input_capabilities_of_runtime :
  Runtime_instance.t -> Llm_provider.Capabilities.capabilities
(** Effective input capabilities of a materialized runtime: provider caps overlaid
    with the model's declarations, constrained by the execution transport.
    Used by reroute, candidate projection, and image delegation. *)

val document_read_as_text : media_type:string -> bool
(** [true] for the eight {!Document_format} formats other than PDF and for
    the {!Text_format} MIME types. A provider document block carries PDF
    only, so the Keeper reads these into text for every runtime: they add no input modality to a turn, and the
    capability gate before a provider call refuses one that is still a
    document block. *)

val unread_text_document :
  'source Agent_core.Types.content_block_with list -> string option
(** The media type of the first document block, top level or inside a tool
    result, that {!document_read_as_text} names. *)

val caps_admit_required_modalities :
  Llm_provider.Capabilities.capabilities -> string list -> bool
(** Shared RFC-0265 modality-admission predicate. Callers that need to preselect
    media-capable runtimes must use this instead of re-deriving checks from
    individual capability booleans. *)

val requires_text_media_projection :
  Llm_provider.Capabilities.capabilities -> required:string list -> bool
(** A turn requiring several natively supported media kinds needs a text
    projection when the runtime does not declare support for their combination.
    [required] is the distinct media list returned by the modality scan.
    Unsupported modalities are projected separately first, so a mixed bundle
    whose remaining natively supported modalities contain at most one non-text
    kind preserves native delivery for that kind. *)

val vision_reader_candidates_of :
  runtimes:Runtime_instance.t list ->
  media:Runtime_schema.media_overrides ->
  ?exclude_id:string ->
  unit ->
  Runtime_instance.t list
(** Ordered fallback vision-reader runtimes for callers whose active runtime
    cannot read images natively: [media.vision_reader] first (when capable),
    followed by auto-discovered healthy [Native_vision_input] runtimes
    (preferring HTTP [Agent_core] bindings over official clients, and healthy
    runtimes over quota-spent/credential-refused/rate-limited ones). None is of
    an account nothing can call ({!Runtime_credential_state.why_not_callable}):
    its request would carry no key, or its client would not start. *)

val vision_reader_candidates :
  ?exclude_id:string -> unit -> Runtime_instance.t list
(** {!vision_reader_candidates_of} over the loaded runtime state
    ({!Runtime.runtimes_and_media}). *)

val vision_readers_not_callable : unit -> (string * string) list
(** The runtimes the file declares that read images and that
    {!vision_reader_candidates} leaves out because nothing can call their
    account ({!Runtime.declared_runtimes_and_media}), each with why. *)

val not_callable_text : (string * string) list -> string
(** Those runtimes and why, on one line. *)

type image_generator_target =
  | Runtime_in_turn of
      { runtime : Runtime_instance.t
      ; contract : Llm_provider.Capabilities.image_output_contract
      }
  | Runtime_images_endpoint of
      { runtime : Runtime_instance.t
      ; dialect : Llm_provider.Capabilities.images_api_dialect
      }
  | Derived_sibling_images_endpoint of
      { source_runtime : Runtime_instance.t
      ; model_id : string
      ; provider_id : string
      ; request_path : string
      ; dialect : Llm_provider.Capabilities.images_api_dialect
      ; label : string
      }
  | Derived_sibling_in_turn of
      { source_runtime : Runtime_instance.t
      ; model_id : string
      ; provider_id : string
      ; contract : Llm_provider.Capabilities.image_output_contract
      ; label : string
      }

val image_generator_target_label : image_generator_target -> string

val runtime_of_image_target : image_generator_target -> Runtime_instance.t
(** The runtime whose account the request is sent on: for a model derived from
    another runtime, that runtime. *)

val image_generator_candidates_of :
  runtimes:Runtime_instance.t list ->
  media:Runtime_schema.media_overrides ->
  ?active_runtime:Runtime_instance.t ->
  ?requested_runtime_id:string ->
  unit ->
  image_generator_target list
(** Ordered image-generation targets: explicit [requested_runtime_id] when
    supplied, otherwise [active_runtime] (if directly image-capable) ->
    [media.image_generator] -> other configured image-capable runtimes ->
    sibling image models of credentialed HTTP runtimes: each catalog provider
    row on the runtime's HTTPS origin whose default model is an
    image-generation model. None is sent on an account nothing can call, as
    {!vision_reader_candidates_of} says. *)

val image_generator_candidates :
  ?active_runtime:Runtime_instance.t ->
  ?requested_runtime_id:string ->
  unit ->
  image_generator_target list
(** {!image_generator_candidates_of} over the loaded runtime state. *)

val image_generator_at : now:float -> ?away:string -> unit -> image_generator_target option
(** Of {!image_generator_candidates}, the first whose account is not known at [now] to
    be spent, refused or limited: what makes an image for a Keeper whose own account
    makes none. [away] is the label of the chosen one, when that one does not answer.
    [None] means that nobody makes images now. That is so too while an [away] of an
    ACP client can be called: its refusal ends the request. *)

val image_generators_not_callable :
  ?active_runtime:Runtime_instance.t ->
  ?requested_runtime_id:string ->
  unit ->
  (string * string) list
(** The targets of the runtimes the file declares that
    {!image_generator_candidates} leaves out because nothing can call their
    account ({!Runtime.declared_runtimes_and_media}), each by its label with
    why. *)

val has_image_generator_of :
  runtimes:Runtime_instance.t list -> ?active_runtime:Runtime_instance.t -> unit -> bool
(** Whether this surface has a configured image target, including targets
    whose account cannot currently be called. The handler reports the account
    fault when it has no callable target. It looks at direct image output before
    catalog siblings. *)

val has_image_generator : ?active_runtime:Runtime_instance.t -> unit -> bool
(** {!has_image_generator_of} over the runtimes the file declares
    ({!Runtime.declared_runtimes_and_media}). *)

val media_walk :
  candidates:Runtime_instance.t list ->
  ?checkpoint_messages:Agent_core.Types.message list ->
  ?initial_messages:Agent_core.Types.message list ->
  Agent_core.Types.content_block list ->
  Runtime_instance.t list
(** Walk for a run that carries media: the [candidates] whose effective
    input capabilities admit every modality the run requires (goal blocks plus
    the checkpoint and initial history), in [candidates] order. [[]] when the
    run requires no media: a text run has no media walk and keeps its lane
    order. *)

val decide_modality_reroute_for_runtime_candidates :
  assigned:Runtime_instance.t ->
  candidates:Runtime_instance.t list ->
  ?checkpoint_messages:Agent_core.Types.message list ->
  ?initial_messages:Agent_core.Types.message list ->
  Agent_core.Types.content_block list ->
  Runtime_instance.t reroute_decision
(** Keeper-dispatch variant over an explicit candidate list. Preserves the
    caller-provided candidate order; the keeper driver passes its lane's
    candidates, so a reroute never leaves the lane. Removes [assigned] from [candidates] before
    selecting, and returns the selected [Runtime_instance.t] itself rather than its id, so
    the caller dispatches to the runtime the decision picked without a second
    lookup. Required modalities are read from [blocks] together with
    [checkpoint_messages] and [initial_messages], so media already in a resumed
    checkpoint counts. *)

val runtime_accepts_image_input : runtime:Runtime_instance.t -> bool
(** Image admission from the selected materialized runtime's unified
    {!Runtime_instance.effective_media_capabilities}, without rereading a
    mutable registry. *)

val runtime_supports_image_output : runtime:Runtime_instance.t -> bool
(** Whether the selected materialized runtime natively produces images
    ([image_output <> No_image_output]). *)

val strip_unsupported_modality_blocks :
  Llm_provider.Capabilities.capabilities ->
  Agent_core.Types.content_block list ->
  Agent_core.Types.content_block list * (string * int) list
(** Media degrade. Drop the [Image]/[Document]/[Audio] blocks
    whose modality [caps] does not admit; keep text/thinking/tool blocks. Descends
    into [ToolResult.content_blocks] and strips there too, keeping the enclosing
    [ToolResult] with its remaining blocks. Returns the kept blocks and a
    per-modality drop count summed across both levels. Covers the same blocks
    [required_modalities_of_content_blocks] reads, so a modality reported as
    required is a modality this function removes.

    A [ToolResult] left with no blocks keeps no structured view
    ([content_blocks = None]), so each provider wire sends its [content]
    string rather than an empty block list — which reaches the OpenAI wires as
    the string ["[]"]. The answer does not depend on who emptied the list:
    a result that arrived with [content_blocks = Some []] comes back with
    [None] too. [content] itself is never rewritten. *)

val strip_unsupported_modality_messages :
  Llm_provider.Capabilities.capabilities ->
  Agent_core.Types.message list ->
  Agent_core.Types.message list * (string * int) list
(** [strip_unsupported_modality_blocks] mapped over each message's content,
    accumulating the per-modality drop count across the message list. *)

val merge_modality_counts :
  (string * int) list -> (string * int) list -> (string * int) list
(** Sum two per-modality drop-count assoc lists. *)

val media_degrade_note :
  runtime_id:string -> (string * int) list -> string option
(** Notice text injected into a degraded turn so model input records that media
    was dropped rather than vanishing. [None] when nothing was dropped. *)

module For_testing : sig
  (** The run's transport wrapper: each request opens its own attempt in the
      capture and closes it by that attempt's handle. *)
  val capture_provider_attempts :
    execution_capture -> Llm_provider.Llm_transport.t -> Llm_provider.Llm_transport.t

  (** The transport kind recorded on an unhandled runner exception; [None]
      when the exception is not known to be a transport failure. *)
  val transport_error_kind_of_exception :
    exn -> Llm_provider.Http_error.network_error_kind option

  val stop_reason_of_cooperative_yield :
    provider_turn_ordinal:int -> turns_used:int -> cooperative_yield_reason -> stop_reason

  (** Fail closed when a streaming deadline (inter-line idle or first-event,
      RFC-AC-037) is configured but [clock] is [None]. The runtime passes the
      clock in {!Eio_context}, the one the keeper driver's watchdog reads. *)
  val decide_clock_for_idle :
    stream_idle_timeout_s:float option ->
    first_event_timeout_s:float option ->
    clock:float Eio.Time.clock_ty Eio.Resource.t option ->
    (float Eio.Time.clock_ty Eio.Resource.t option, Agent_core.Error.t) result

  val required_modalities_of_content_blocks :
    Agent_core.Types.content_block list -> string list


  val content_blocks_for_run :
    initial_messages:Agent_core.Types.message list ->
    goal_blocks:Agent_core.Types.content_block list ->
    Agent_core.Types.content_block list


  val required_modalities_of_messages :
    Agent_core.Types.message list -> string list

  val required_modalities_for_run :
    initial_messages:Agent_core.Types.message list ->
    goal_blocks:Agent_core.Types.content_block list ->
    string list

  val required_modalities_for_run_with_checkpoint :
    checkpoint_messages:Agent_core.Types.message list ->
    initial_messages:Agent_core.Types.message list ->
    goal_blocks:Agent_core.Types.content_block list ->
    string list

  val caps_admit_required_modalities :
    Llm_provider.Capabilities.capabilities -> string list -> bool

  val validate_content_blocks_for_run_against_capabilities :
    provider_label:string ->
    Llm_provider.Capabilities.capabilities ->
    initial_messages:Agent_core.Types.message list ->
    goal_blocks:Agent_core.Types.content_block list ->
    (unit, Agent_core.Error.t) result

  val validate_content_blocks_for_run_against_capabilities_with_checkpoint :
    provider_label:string ->
    Llm_provider.Capabilities.capabilities ->
    checkpoint_messages:Agent_core.Types.message list ->
    initial_messages:Agent_core.Types.message list ->
    goal_blocks:Agent_core.Types.content_block list ->
    (unit, Agent_core.Error.t) result

  val validate_content_blocks_against_capabilities :
    provider_label:string ->
    Llm_provider.Capabilities.capabilities ->
    Agent_core.Types.content_block list ->
    (unit, Agent_core.Error.t) result

  val apply_runtime_model_input_capabilities :
    Llm_provider.Capabilities.capabilities ->
    Runtime_schema.model_capabilities ->
    Llm_provider.Capabilities.capabilities

  val select_agent_result :
    checkpoint:'checkpoint option ->
    resume:('checkpoint -> 'result) ->
    build:(unit -> 'result) ->
    'result
end

(** {1 Build / resume / run} *)

val build :
  sw:Eio.Switch.t ->
  net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
  config:config ->
  (Agent_core.Agent.t, Agent_core.Error.t) result
(** Builds an [Agent_core.Agent.t] from a {!config} ready for a
    fresh run over the HTTP provider transport. A supplied model-input
    projection is checked on every returned provider-message bundle, including
    nested tool-result media, against this build's input capability snapshot. *)

val resume_from_checkpoint :
  sw:Eio.Switch.t ->
  net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
  config:config ->
  checkpoint:Agent_core.Checkpoint.t ->
  (Agent_core.Agent.t, Agent_core.Error.t) result
(** Resumes from a persisted checkpoint.  Uses
    [Runtime_agent_context.prepare_resume] to reconcile
    [checkpoint.turn_count] with the current config. The supplied projection
    receives the original checkpoint history and has the same final-message
    capability check as {!build}; validation does not rewrite the checkpoint. *)

val run :
  sw:Eio.Switch.t ->
  net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
  config:config ->
  ?agent_core_checkpoint:Agent_core.Checkpoint.t ->
  ?on_event:(Agent_core.Types.sse_event -> unit) ->
  ?on_yield:(unit -> unit) ->
  ?on_resume:(unit -> unit) ->
  ?agent_ref:Agent_core.Agent.t option ref ->
  ?cooperative_yield_probe:cooperative_yield_probe ->
  ?input_metadata:Agent_core.Types.metadata ->
  execution_capture:execution_capture ->
  string ->
  (run_result, run_failure) result
(** Runs an Agent Core agent against [goal]. When
    [agent_core_checkpoint] is present, {!resume_from_checkpoint}
    is used; otherwise {!build} produces a fresh agent.
    Returns the wrapped {!run_result}; a failure carries the attempts
    [execution_capture] recorded, see {!run_failure}.
    [on_event] observes actual SSE events when the resolved model supports
    native streaming. Otherwise the run keeps sync JSON dispatch and emits
    synthetic events for each successful provider response, before existing
    after-turn hooks inspect it. These events describe completed content;
    they do not claim incremental provider delivery. Failed requests emit
    no synthetic response. *)

val run_blocks :
  sw:Eio.Switch.t ->
  net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
  config:config ->
  ?agent_core_checkpoint:Agent_core.Checkpoint.t ->
  ?on_event:(Agent_core.Types.sse_event -> unit) ->
  ?on_yield:(unit -> unit) ->
  ?on_resume:(unit -> unit) ->
  ?agent_ref:Agent_core.Agent.t option ref ->
  ?cooperative_yield_probe:cooperative_yield_probe ->
  ?allow_model_retry:(turn:int -> bool) ->
  ?model_retry_failover:Agent_core.Agent.Advanced.model_retry_failover ->
  ?on_model_retry_attempt:(unit -> unit) ->
  ?input_metadata:Agent_core.Types.metadata ->
  execution_capture:execution_capture ->
  Agent_core.Types.content_block list ->
  (run_result, run_failure) result
(** Runs an Agent Core agent against structured user-authored content blocks.
    [on_event] follows the same streaming-capability rule as {!run}.
    [input_metadata] (default empty) is stamped on the User message AGENT_CORE
    appends for these blocks. With a model-input projection, modality admission
    checks its actual returned provider messages; without one, the canonical
    initial/checkpoint history and these blocks are checked before building. *)

val continue_from_checkpoint :
  sw:Eio.Switch.t ->
  net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
  config:config ->
  checkpoint:Agent_core.Checkpoint.t ->
  ?on_event:(Agent_core.Types.sse_event -> unit) ->
  ?on_yield:(unit -> unit) ->
  ?on_resume:(unit -> unit) ->
  ?agent_ref:Agent_core.Agent.t option ref ->
  ?cooperative_yield_probe:cooperative_yield_probe ->
  execution_capture:execution_capture ->
  unit ->
  (run_result, run_failure) result
(** Resumes the checkpoint's next provider turn without appending another User
    message. The checkpoint must already contain the caller-authored request and
    every completed tool result. This is for same-turn continuation after a
    typed incomplete provider terminal, not for starting a new Keeper turn.
    [on_event] follows the same streaming-capability rule as {!run}. Modality
    admission uses the same projected-versus-canonical boundary as {!run_blocks}. *)

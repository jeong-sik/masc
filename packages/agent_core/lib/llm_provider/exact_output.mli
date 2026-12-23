type measurement_dispatch_fact =
  | No_measurement_dispatch
  | Measurement_dispatch_unknown
  | Measurement_dispatch_started

type measurement_outcome =
  | Measurement_not_required
  | Measurement_succeeded
  | Measurement_unsupported
  | Measurement_local_invalid
  | Measurement_transport_failed
  | Measurement_invalid_response
  | Measurement_fence_rejected
  | Measurement_cancelled

type measurement_evidence =
  { dispatch : measurement_dispatch_fact
  ; outcome : measurement_outcome
  }

type measurement_operation_id

type measurement_receipt_phase =
  | Measurement_fence_committed
  | Measurement_wire_started
  | Measurement_terminal

(** Provider-neutral, exact structured-output Single Surface.

    The canonical downstream path is [Agent_core.Exact_output]. The
    [Llm_provider.Exact_output] path is the same packaged module, not a second
    contract or entrypoint.

    The caller supplies an immutable AGENT_CORE resolver snapshot, one exact target
    reference, messages, a raw domain JSON schema, and the minimum guarantee. Provider
    config, wire response formats, schema envelopes, capability overrides,
    tools, per-call reasoning overrides, token measurement, and retry/fallback are
    deliberately absent from the request interface. Declared bindings retain
    their explicit request controls in the resolver snapshot. *)

type resolver_snapshot
type admitted_target
type catalog_generation
type catalog_evidence
type target_identity
type selected_target
type output_requirement
type ready_plan
type attempt
type receipt
type call_id
type schema_fingerprint
type flow_candidate
type flow_snapshot
type flow_attempt
type flow_success

type catalog_document =
  { source : string
  ; contents : string
  }

(** The credential a binding sends, as the binding resolved it. An exact
    request on a binding sends the key that binding's ordinary requests carry
    -- not a second read of an environment name, which the deployment's
    credential selection may resolve differently. An environment name that
    resolved to nothing stays named, so the refusal can say which one. *)
type binding_credential =
  | Credential_not_declared  (** The binding names no credential. *)
  | Credential_resolved of Secret.t
  | Credential_unresolved of { environment_variable : string }

(** What a slot's deployment declares about its model for exact output. The
    binding's [model_capabilities_override] is not this declaration: a
    deployment can fill that override from the catalog's own answer, and a
    copy of what the catalog answers states nothing about the model. *)
type model_declaration =
  | No_model_declaration
      (** Only a catalog model row answers for the model. A model the catalog
          has no row for leaves the slot out as [Target_model]. *)
  | Declared_model of Capabilities.capabilities
      (** What the deployment declares the model answers with. Where the
          catalog has the binding's provider row and no row for its model,
          the slot binds to that provider row and answers with these. A
          model row, where there is one, answers instead. *)

(** One exact-output slot: the binding it names. A caller that already holds
    that binding as the typed config its ordinary requests run on -- a
    deployment does -- passes it whole instead of copying a field list into
    this module: the wire, the model, the capability override, the thinking
    and effort controls and the connect deadline are all read from it. Three
    defects came from copying a subset instead: the connect deadline
    (#37004), the declared effort (#37326) and the wire itself (#37674).
    [target_ref] is the slot id the lane configuration names, conventionally
    "<provider>.<model>". *)
type declared_target =
  { target_ref : string
  ; binding : Provider_config.t
  ; credential : binding_credential
  ; body_timeout_s : float option
      (** The exact request's body deadline. It is the one request fact a
          binding does not carry: ordinary requests stream, and this one does
          not. *)
  ; model_declaration : model_declaration
      (** Read only when the catalog has no row for the binding's model. *)
  }

type resolver_catalog_input =
  | Embedded_default
  | Embedded_with_targets of declared_target list
      (** The embedded catalog for provider and model facts, plus the slots the
          caller declares. The embedded catalog carries no [[targets]] rows of
          its own, so these are the whole target set. Their ids are told apart
          as written, upper and lower case included. *)
  | Full_replacement of catalog_document

type target_ref_error =
  | Empty_target_ref
  | Invalid_target_ref

type resolver_catalog_source =
  | Embedded_catalog
  | Full_replacement_catalog

type resolver_collision =
  | Duplicate_provider_identity
  | Duplicate_target_identity
  | Provider_alias_shadow

type resolver_binding_component =
  | Target_provider
  | Target_model

type target_binding_policy =
  | Require_all_target_bindings
  | Exclude_unbound_targets

type rejected_target_binding =
  { target_ref : string
  ; component : resolver_binding_component
  }

type resolver_endpoint_error =
  | Malformed_base_url
  | Base_url_userinfo_not_allowed
  | Base_url_query_not_allowed
  | Base_url_fragment_not_allowed
  | Invalid_request_path
  | Unsupported_gemini_request_path
  | Invalid_gemini_model_path

type resolver_snapshot_error =
  | Catalog_parse_failed of
      { source : resolver_catalog_source
      ; detail : string
      }
  | Target_catalog_invalid of
      { source : resolver_catalog_source
      ; detail : string
      }
  | Catalog_collision of resolver_collision
  | Target_binding_missing of
      { target_ref : string
      ; component : resolver_binding_component
      }
  | Target_endpoint_invalid of
      { target_ref : string
      ; cause : resolver_endpoint_error
      }

type minimum_guarantee =
  | Json_syntax
  (** Prompt-only JSON contract.  AGENT_CORE appends the schema instruction and
          validates the response locally; it does not send a provider-native
          response-format request. *)
  | Provider_schema (** Explicit opt-in to a provider-native schema request. *)

type actual_assurance =
  | Json_syntax_only
  | Provider_schema_requested

type target_selection_error

type target_catalog_admission_error =
  | Target_ref_rejected of target_ref_error
  | Target_not_in_catalog of string

type wire_admission_error
type admission_error

type request_body_projection = private { actual_bytes : int }

type token_capacity_rejection =
  | Capacity_evidence_not_yet_valid of
      { now_unix_s : int
      ; checked_at_unix_s : int
      }
  | Capacity_evidence_expired of
      { now_unix_s : int
      ; expires_at_unix_s : int
      }
  | Capacity_boundary_unknown of
      { input_tokens : int
      ; accepted_through_tokens : int
      ; rejected_from_tokens : int option
      }
  | Capacity_input_rejected of
      { input_tokens : int
      ; accepted_through_tokens : int
      ; rejected_from_tokens : int
      }

type input_capacity_disposition =
  | Token_measurement_required of
      { accepted_through_tokens : int
      ; rejected_from_tokens : int option
      }
  | Context_window_exceeded of
      { input_tokens : int
      ; reserved_output_tokens : int
      ; max_context_tokens : int
      }
  | Token_capacity_rejected of token_capacity_rejection

type candidate_rejection_disposition =
  | Runtime_slot_unavailable
  | Runtime_contract_rejected
  | Input_contract_rejected
  | Output_requirement_rejected
  | Input_capacity of input_capacity_disposition
  | Request_preparation_failed
  | Seats_full
      (** Every permit of this endpoint was held, and a later candidate's
          permit was taken: the walk passed this candidate and does not come
          back to it. Not a provider verdict. *)

type plan_provenance

type effect_phase =
  | Not_started
  | Before_dispatch
  | Dispatch_started
  | Response_received
  | Terminal

(** Provider-neutral response evidence owned by AGENT_CORE. Detailed headers and
    provider metadata remain opaque; consumers compare only its fingerprint. *)
type provider_trace

type raw_response =
  { body : string
  ; body_sha256 : string
  }

(** The provider's own verdict on one dispatched request, projected from
    {!Retry.api_error} onto the two facts an exact flow acts on: the status the
    response carried, and which refusal it was. The full [api_error] is not
    carried because its payloads (messages, serving constraints) would enter
    flow evidence, which fingerprints and persists what it holds.

    Every constructor of [Retry.api_error] maps to exactly one constructor here,
    so a new provider failure kind cannot reach a flow as an unclassified one. *)
type provider_refusal =
  | Request_body_refused
      (** The provider refused this request's size. A smaller input may succeed
          and the frozen lane's successor may accept this one. *)
  | Refusal_body_not_received
      (** The status and headers arrived, but the refusal body did not finish
          inside the caller's window. Its cause remains unknown and does not
          authorize successor dispatch. *)
  | Rate_limited
      (** The provider's quota for this binding is spent. The request itself was
          acceptable, so a successor binding with its own quota may serve it. *)
  | Overloaded
  | Server_error
  | Auth_failed
  | Authorization_refused
  | Payment_required
  | Invalid_request
      (** HTTP 400 or 422: the provider refused the request without naming a
          size. *)
  | Unclassified_status
      (** A status no other constructor names (3xx, 405, 408, 409, ...). The
          provider did not refuse the request as 400 or 422 do, so it is kept
          apart from {!Invalid_request}. Consumers older than this constructor
          read it as they read {!Invalid_request}. *)
  | Not_found
  | Context_overflow
  | Input_capacity
  | Network_error
  | Connect_failed
      (** The connection to the binding's host did not open, so the request was
          not sent. Stored as [connect_failed], apart from [network_error]. *)
  | Timeout

type generation_dispatch_fact =
  | No_generation_dispatch
  | Generation_dispatch_started

(** The provider's typed stop reason for an answer that ended without one
    structured output. [Types.MaxTokens] and [Types.ContextWindowExceeded] are
    not here: they are {!Output_limit_reached} and {!Window_reached}. *)
type incomplete_stop = Exact_output_plan.incomplete_stop =
  | End_turn
  | Tool_use
  | Stop_sequence
  | Refusal
  | Content_filter
  | Repetition_truncation
  | Pause_turn
  | Compaction
  | Unmatched_tool_calls
  | Unknown_stop of string

(** The provider stop reason this incomplete stop came from. *)
val stop_reason_of_incomplete_stop : incomplete_stop -> Types.stop_reason

(** What a response that stopped at the model's window had produced. *)
type window_output = Exact_output_plan.window_output =
  | No_output
      (** The empty answer as every completion consumer reads it
          ({!Complete_common.has_no_output}): no content block and no tool
          call that could not be read. The provider parser may have reported
          it as an empty completion, or it reached normalization. *)
  | Partial_output
      (** The answer carried a content block or a tool call that could not be
          read, and it was not one structured output. *)

(** Why one dispatched or dispatching attempt failed. Every cause belongs to
    the binding or to its answer, never to masc's wiring: the plan parsed its
    URL and headers when it was frozen, the flow always runs on a clock, and
    each attempt is started once by the step that allocated it. *)
type execution_error_cause =
  | Completion_failed of
      { error : Http_client.http_error
      ; dispatch : generation_dispatch_fact
      }
      (** A provider failure without a more specific Exact cause, carrying the
          typed transport error that produced it -- a network failure, a
          deadline, a provider terminal or a classified
          provider failure such as a hard quota or an empty completion -- and
          whether the request had been sent when it failed. An HTTP refusal is
          {!Provider_response_refused} and never arrives here.
          The receipt may already contain response headers, for example when
          provider parsing fails. This cause alone does not authorize a
          dispatched retry. *)
  | Response_body_deadline_exceeded
      (** Successful HTTP response headers arrived, but the explicitly declared
          total deadline expired before its body completed. No complete body,
          provider trace or accepted domain result exists. The one dispatch
          remains recorded; remote cancellation or billing is not implied. *)
  | Provider_response_refused of
      { http_status : int
      ; refusal : provider_refusal
      ; retry_after_s : float option
          (** The provider's Retry-After, in seconds, when a [Rate_limited]
              or [Payment_required] refusal carried a parseable body/header
              hint (body takes priority). [None] for other refusals.
              Not part of flow evidence. *)
      }
  | Provider_context_overflow of
      { error : Http_client.http_error
      ; http_status : int option
      ; dispatch : generation_dispatch_fact
      }
      (** The provider codec typed a context overflow. It keeps that type
          whether the receipt has an HTTP status or not; [None] never invents
          a response status. The original typed error and dispatch fact stay
          available to older consumers. *)
  | Output_limit_reached
      (** The normalized provider stop reason is [Types.MaxTokens]. No JSON
          output was accepted; distinct from refusal and other incomplete stops. *)
  | Window_reached of { output : window_output }
      (** The provider typed a stop at the model's context window
          ([Types.ContextWindowExceeded]), with or without text. The provider
          answered and spent one generation, so this is not a refusal. The
          input and the output together reached the window: a size fact about
          the question, with or without text.

          Consumers older than this constructor keep the reading they gave the
          same answer before it: without text, the input's context overflow;
          with text, an unusable output. *)
  | Incomplete_output of { stop : incomplete_stop }
      (** The answer stopped for [stop] without one structured output. *)
  | Missing_output
  | Ambiguous_output of int
  | Unexpected_output_content
  | Invalid_json_output

(** Stable lowercase token for one refusal, for logs and evidence detail. *)
val provider_refusal_to_string : provider_refusal -> string

type execution_error =
  { call_id : call_id
  ; receipt : receipt
  ; cause : execution_error_cause
  ; raw_response : raw_response option
  }

type success =
  { call_id : call_id
  ; receipt : receipt
  ; output : Yojson.Safe.t
  ; provenance : plan_provenance
  ; raw_response : raw_response
  ; usage : Types.api_usage option
      (** The usage of this one attempt, as the wire's own response
          parser read it in the same parse of the body that [output] comes
          from. Its meaning is {!Types.api_usage}'s: [input_tokens] is the
          inclusive prompt total on every wire, the Anthropic exclusive count
          already normalized.

          [Some] carries exactly what that parser read, and the parsers fill
          a count the body left out with 0 (#38669). On the OpenAI-compatible
          and Gemini wires an empty usage object is [Some] of all zeros, so a
          0 here may mean "not reported". The Anthropic parser instead fails
          the response when its input or output count is missing. [None]
          means the parser produced no usage: the body had no usage report,
          or, on Ollama, it reported zero for both the prompt and the output
          count.

          [cost_usd] preserves a finite, nonnegative provider-reported charge
          on OpenAI-compatible responses, including an explicit zero charge.
          An absent or invalid charge remains [None]; [None] does not establish
          zero cost. This is a reported charge, not a catalog-price estimate.

          It is not the flow's cost. An earlier candidate the caller rejected
          semantically keeps its own [success], and so its own usage, in
          [prior_rejections]. An earlier attempt that failed after the
          provider answered (invalid JSON output, a normalization failure)
          carries no typed usage although the provider may have billed it.
          Summing this field over a flow therefore undercounts.

          A [success] exists only for an HTTP exact execution: an executor
          outside AGENT_CORE, such as an official-client CLI slot, never
          produces one, so no usage reaches a caller through this record for
          such a slot. *)
  }

(** Provider-neutral identity for one caller-labelled candidate in a frozen
    exact flow. The target fields remain opaque and can only be projected to
    their stable fingerprints. *)
type flow_candidate_identity =
  { candidate_id : string
  ; catalog_generation : catalog_generation
  ; catalog_evidence : catalog_evidence
  ; target_identity : target_identity
  }

type flow_id
type flow_visit_ordinal
type candidate_visit_count

type flow_candidate_visit = private
  { flow_id : flow_id
  ; ordinal : flow_visit_ordinal
  ; identity : flow_candidate_identity
  }

type flow_measurement_receipt

type measurement_receipt_snapshot = private
  { operation_id : measurement_operation_id
  ; flow_id : flow_id
  ; visit_ordinal : flow_visit_ordinal
  ; candidate_id : string
  ; candidate_binding_sha256 : string
  ; catalog_generation_fingerprint : string
  ; catalog_evidence_sha256 : string
  ; request_body_sha256 : string
  ; phase : measurement_receipt_phase
  ; dispatch : measurement_dispatch_fact
  ; outcome : measurement_outcome option
  }

type measurement_receipt_snapshot_decode_error =
  | Measurement_receipt_snapshot_malformed_json of string
  | Measurement_receipt_snapshot_invalid_fields
  | Measurement_receipt_snapshot_unknown_format of string
  | Measurement_receipt_snapshot_unsupported_version of int
  | Measurement_receipt_snapshot_invalid_field of string
  | Measurement_receipt_snapshot_integrity_mismatch

type measurement_receipt_transition_conflict =
  | Measurement_operation_mismatch
  | Measurement_operation_binding_mismatch
  | Measurement_invalid_commit_phase of measurement_receipt_phase
  | Measurement_invalid_previous_boundary of
      { phase : measurement_receipt_phase
      ; dispatch : measurement_dispatch_fact
      ; outcome : measurement_outcome option
      }
  | Measurement_phase_regression of
      { previous_phase : measurement_receipt_phase
      ; incoming_phase : measurement_receipt_phase
      }
  | Measurement_evidence_conflict

type measurement_receipt_transition =
  | Measurement_dispatch_intent
  | Measurement_terminal_advance
  | Measurement_idempotent_replay
  | Measurement_transition_conflict of measurement_receipt_transition_conflict

type candidate_rejection_receipt

type admitted_flow_candidate =
  { visit : flow_candidate_visit
  ; plan_fingerprint : string
  ; request_body_sha256 : string
  ; provenance : plan_provenance
  ; measurement : measurement_evidence
  }

type candidate_admission =
  | Candidate_admitted of admitted_flow_candidate
  | Candidate_rejected of candidate_rejection_receipt

type flow_candidate_error = Blank_flow_candidate_id

type flow_snapshot_error =
  | Duplicate_flow_candidate_id of
      { candidate_id : string
      ; first_position : int
      ; duplicate_position : int
      }

(** Construct one provider-neutral candidate from a catalog-admitted target.
    Credential selection remains frozen but unresolved until this candidate is
    reached by the declared-order flow. The trimmed caller identity must be
    nonempty and is otherwise opaque to AGENT_CORE. *)
val make_flow_candidate
  :  id:string
  -> admitted_target:admitted_target
  -> (flow_candidate, flow_candidate_error) result

val flow_candidate_identity : flow_candidate -> flow_candidate_identity

(** Freeze one nonempty caller-declared candidate order and its immutable
    domain input. This validates only flow topology. Credential selection and
    exact request admission are deferred until each candidate is reached.
    No preference store, provider ranking, or future observation may reorder the
    snapshot. *)
val snapshot_flow
  :  first:flow_candidate
  -> rest:flow_candidate list
  -> messages:Types.message list
  -> output_requirement
  -> (flow_snapshot, flow_snapshot_error) result

(** Parse exactly one typed catalog input and freeze a private immutable target
    map. The default input is the embedded AGENT_CORE catalog, whose rows are
    the only place a provider fact is written, and the only place a model fact
    is written except a declared target's [Declared_model] for a model the
    catalog has no row for. A full replacement,
    supplied as owned bytes or a file path, suppresses every embedded row.
    Provider endpoints and credentials come from the declared target binding.
    Invalid paths, syntax, collisions, and endpoint declarations fail closed.
    [Require_all_target_bindings] also rejects the snapshot when any target has
    no exact provider row, or neither a model row nor a [Declared_model] under
    that provider. [Exclude_unbound_targets] instead records and
    excludes only those targets; callers must inspect
    [resolver_rejected_target_bindings] and decide whether their required target
    set remains available. Missing, invalid, or read-failed credentials are
    frozen as per-target outcomes for [resolve_target]. No source falls back to
    the embedded catalog. *)
val load_resolver_snapshot
  :  ?target_binding_policy:target_binding_policy
  -> ?catalog:resolver_catalog_input
  -> unit
  -> (resolver_snapshot, resolver_snapshot_error) result

(** What [load_resolver_snapshot] refuses in the base URL and the request path
    of a binding. One such target costs the caller the whole snapshot, so a
    deployment asks this of a binding before it declares it. A model name that
    makes no Gemini path is refused there too and not said here. *)
val binding_address_error : Provider_config.t -> resolver_endpoint_error option

val resolver_catalog_generation : resolver_snapshot -> catalog_generation
val resolver_catalog_evidence : resolver_snapshot -> catalog_evidence
val resolver_rejected_target_bindings
  :  resolver_snapshot
  -> rejected_target_binding list

(** The row the catalog does not have for a target. One without a model row is
    still bound when it brings a [Declared_model]. *)
val missing_catalog_row
  :  Model_catalog.t
  -> provider_ref:string
  -> model_id:string
  -> resolver_binding_component option

val catalog_generation_fingerprint : catalog_generation -> string
val catalog_evidence_sha256 : catalog_evidence -> string
val target_identity_fingerprint : target_identity -> string
val selected_target_identity : selected_target -> target_identity
val selected_target_catalog_generation : selected_target -> catalog_generation
val selected_target_catalog_evidence : selected_target -> catalog_evidence

(** Validate [value], prove that its exact identity exists in [resolver_snapshot],
    and capture that frozen target together with its catalog generation and
    evidence. Credential outcomes are intentionally deferred to [resolve_target]. *)
val admit_target_ref
  :  resolver_snapshot
  -> string
  -> (admitted_target, target_catalog_admission_error) result

(** Resolve the binding captured by [admit_target_ref]. This performs no map,
    environment, global, alias, default-model, ranking, probing, or fallback
    lookup. It injects an available frozen secret into a fresh provider config,
    or reports the frozen missing, invalid, or read-failed credential outcome. *)
val resolve_target : admitted_target -> (selected_target, target_selection_error) result

val admitted_target_with_max_tokens : admitted_target -> int -> admitted_target
(** Rebuild an admitted target with its request [max_tokens] set to the given
    output budget, leaving the binding identity untouched. A lane declares its
    own budget; the catalog's [max_output_tokens] is a validation bound and
    must not be sent as the request budget. *)

val admitted_target_with_enable_thinking : admitted_target -> bool -> admitted_target
(** Rebuild an admitted target with its request [enable_thinking] set to the
    lane's choice. The target identity still names the slot's declared
    binding, including its catalog [enable_thinking]; the lane's choice lives
    in the request body and therefore in the plan fingerprint. The flag reaches
    the wire only where the model's thinking control can carry it. *)

(** Brand an opaque domain JSON schema. AGENT_CORE never interprets domain keys as a
    provider wire envelope; it always constructs the selected target's wire
    envelope itself. *)
val schema_instruction_text : output_requirement -> string
(** The exact sentence the ready-admission path appends to the prompt when
    the wire cannot carry the schema ([Off] and [JsonMode] response formats):
    the canonical schema JSON prefixed with the one-JSON-value instruction.
    Exported so non-HTTP executors (official-client lane slots) instruct the
    model with the same words instead of a drifting local copy. *)

val make_output_requirement
  :  schema:Yojson.Safe.t
  -> minimum_guarantee:minimum_guarantee
  -> output_requirement

val domain_schema : output_requirement -> Yojson.Safe.t
(** The schema the requirement was built with, unbranded. Exported for the
    same reason as {!schema_instruction_text}: an executor whose transport
    carries a schema of its own — the official-client CLIs take one on the
    command line — has to hand over the caller's schema rather than a local
    copy that can drift from it. *)

(** Project the exact serialized generation-body size for one catalog-admitted
    target without resolving credentials, allocating an attempt, measuring
    tokens, or dispatching. The same provider serializer and output requirement
    transformation used by admission produce [actual_bytes]. This function is
    not a token/context-fit oracle and measures the body against nothing:
    callers must not convert bytes to tokens or infer a context boundary from
    it. *)
val project_request_body
  :  target:admitted_target
  -> messages:Types.message list
  -> output_requirement
  -> (request_body_projection, admission_error) result

type projection_target = private
  { config : Provider_config.t
  ; capabilities : Capabilities.capabilities
  ; anthropic_thinking_control : Capabilities.anthropic_thinking_control option
  ; body_timeout_s : float option
  ; declared_headers : Exact_output_declared_headers.t
      (** The binding's own request headers the exact request sends. *)
  ; model_admitted : bool
  }

val projection_target : admitted_target -> projection_target

type binding_observation = Exact_output_plan.binding_observation = private
  { provider_id : string option
  ; model_id : string
  ; provider_kind : Provider_config.provider_kind
  ; endpoint : string
  }

val admitted_target_binding : admitted_target -> binding_observation
(** Credential-free binding of this immutable admitted handle. Uses the
    generation URL constructor, including Gemini's model path, and removes
    userinfo, query and fragment. This is current admission evidence only;
    use the generation snapshot for a historical execution's binding. *)
(** The credential-free immutable request projection captured by
    {!admit_target_ref}. It carries the config the exact request will run on,
    including the [max_tokens] a lane's declared output budget set. *)

val admission_error_reason : admission_error -> string
(** One readable line naming the refusing condition ("unsupported_image_input",
    "wire_admission_rejected:unsupported_target_model(...)"), for logs and
    failure records. Kind names match the evidence-JSON kinds so one grep
    finds both spellings. *)

(** Pure admission. It performs no token-count request, estimation, provider
    completion, or global admission. The returned immutable plan freezes one
    selected target and one serialized request. *)
val admit
  :  target:selected_target
  -> messages:Types.message list
  -> output_requirement
  -> (ready_plan, admission_error) result

val plan_provenance : ready_plan -> plan_provenance
val plan_provenance_source_schema_fingerprint : plan_provenance -> schema_fingerprint

val plan_provenance_effective_schema_fingerprint
  :  plan_provenance
  -> schema_fingerprint option

val plan_provenance_actual_assurance : plan_provenance -> actual_assurance
val plan_provenance_catalog_generation : plan_provenance -> catalog_generation
val plan_provenance_catalog_evidence : plan_provenance -> catalog_evidence
val plan_provenance_target_identity : plan_provenance -> target_identity
val plan_fingerprint : ready_plan -> string
val connect_timeout_s : ready_plan -> float option
val body_timeout_s : ready_plan -> float option
val schema_fingerprint_to_string : schema_fingerprint -> string

type start_attempt_error = Call_id_generation_failed of string

type measurement_start_error = Measurement_operation_id_generation_failed of string

type flow_start_error = Flow_id_generation_failed of string

(** Allocate a fresh, independent execution attempt for an admitted plan.
    [admit] remains pure and the same immutable plan may start multiple attempts.
    Each attempt owns an opaque call identity and affine execution state. *)
val start_attempt : ready_plan -> (attempt, start_attempt_error) result

(** Allocate one fresh outer-flow identity and precompute one immutable visit
    for each frozen candidate. This performs no credential selection, request
    admission, call identity allocation, callback, or network effect. A new
    invocation always creates a new flow; restart resume belongs to the
    caller's authenticated durable journal. [admission_class] is the class
    this flow queues as on every endpoint whose permits are all held; see
    {!Provider_admission.take_first_seat}. Every caller names it. *)
val start_flow
  :  admission_class:Admission_class.t
  -> flow_snapshot
  -> (flow_attempt, flow_start_error) result

val call_id_to_string : call_id -> string
val flow_id_to_string : flow_id -> string
val flow_visit_ordinal_to_int : flow_visit_ordinal -> int
val flow_attempt_id : flow_attempt -> flow_id
val attempt_receipt : attempt -> receipt
val receipt_call_id : receipt -> call_id
val receipt_phase : receipt -> effect_phase
val receipt_dispatch_count : receipt -> int
val receipt_http_status : receipt -> int option
val receipt_provider_trace : receipt -> provider_trace option
val provider_trace_fingerprint : provider_trace -> string
(** The existing v1 transport/body fingerprint does not directly encode the
    separate lifecycle observation. *)
val receipt_plan_fingerprint : receipt -> string
val receipt_request_body_sha256 : receipt -> string
val receipt_catalog_generation : receipt -> catalog_generation
val receipt_catalog_evidence : receipt -> catalog_evidence
val receipt_target_identity : receipt -> target_identity

(** Immutable generation-receipt fact captured from one atomic state read. *)
type generation_receipt_snapshot
type response_family = Openai_responses_codec | Other_http_codec

val receipt_snapshot : receipt -> generation_receipt_snapshot
(** Capture phase, status and any published lifecycle observation together. *)

val generation_receipt_snapshot_phase : generation_receipt_snapshot -> effect_phase
val generation_receipt_snapshot_dispatch_count : generation_receipt_snapshot -> int
val generation_receipt_snapshot_generation_dispatched : generation_receipt_snapshot -> bool
(** Immutable actual generation-dispatch fact; never inferred from measurement
    activity, phase labels or billing assumptions. *)

val generation_receipt_snapshot_http_status : generation_receipt_snapshot -> int option
(** Actual HTTP response-header status observed for this visit, captured with
    the snapshot's phase in one state read. [None] means no status was
    captured; it does not establish whether a response or an execution
    occurred. A status does not prove that the body completed or that the
    provider's model turn has terminated. This in-memory snapshot alone is
    not a durable execution proof. *)

val generation_receipt_snapshot_response_family
  :  generation_receipt_snapshot -> response_family
(** The frozen plan's wire family, retained even if no response arrived. *)

val generation_receipt_snapshot_response_body_sha256
  :  generation_receipt_snapshot
  -> string option
(** Digest of the complete response body captured for this attempt, copied
    with status and lifecycle from one receipt state. [None] can mean the body
    was incomplete or its trace had not yet been published; it is not evidence
    that the provider did not respond. This is not the request body digest. *)

val generation_receipt_snapshot_responses_lifecycle
  :  generation_receipt_snapshot
  -> Backend_openai_responses.lifecycle_observation option
(** The Responses status/error-envelope observation produced while parsing this
    attempt's own body, copied with the phase and status from the same
    immutable snapshot. [None] means it was not captured; it can also describe
    another codec, an incomplete body, or an unexpected parser failure. Receipt
    publication can expose a terminal phase before the trace is published, so
    [None] may also be a temporary observation. This does not establish that the
    remote execution terminated. *)

val generation_receipt_snapshot_usage : generation_receipt_snapshot -> Types.api_usage option
(** Usage reported for this generation from the same immutable state as its
    response digest. A decoded report survives output normalization and domain
    rejection. [None] means no decoded usage was published for this attempt. *)

val generation_receipt_snapshot_call_id : generation_receipt_snapshot -> call_id
val generation_receipt_snapshot_plan_fingerprint : generation_receipt_snapshot -> string

val generation_receipt_snapshot_request_body_sha256
  :  generation_receipt_snapshot
  -> string

val generation_receipt_snapshot_binding
  : generation_receipt_snapshot -> binding_observation
(** Credential-free endpoint and provider/model frozen in this exact plan. *)

val generation_receipt_snapshot_execution_started_at
  : generation_receipt_snapshot -> float option
val generation_receipt_snapshot_execution_finished_at
  : generation_receipt_snapshot -> float option
(** Host wall-clock seconds at entry to and return from the generation
    executor, captured with phase/status in one immutable state read. [None]
    means unobserved. A finish is not a remote terminal or semantic success;
    cancellation may leave a start without a finish. These times do not
    include admission/token measurement or imply that a POST was sent. *)

(** One immutable outer-flow binding. The opaque candidate identity and one-shot
    execution receipt travel together; consumers do not rebuild that join from
    coordinator or target strings. *)
type flow_attempt_receipt = private
  { visit : flow_candidate_visit
  ; receipt : receipt
  }

(** Immutable evidence copy of one generation attempt. *)
type flow_attempt_snapshot = private
  { visit : flow_candidate_visit
  ; receipt : generation_receipt_snapshot
  }

type flow_advance_failure_snapshot =
  | Flow_advance_candidate_rejected of candidate_rejection_receipt
  | Flow_advance_execution_failed of
      { candidate : flow_attempt_snapshot
      ; cause : execution_error_cause
      ; raw_response_sha256 : string option
      }

type flow_advance_receipt = private
  { failed : flow_advance_failure_snapshot
  ; next : flow_candidate_visit
  }

val candidate_visit_count_to_int : candidate_visit_count -> int
val measurement_operation_id_to_string : measurement_operation_id -> string

val flow_measurement_receipt_snapshot
  :  flow_measurement_receipt
  -> measurement_receipt_snapshot

val measurement_receipt_operation_id
  :  measurement_receipt_snapshot
  -> measurement_operation_id

val measurement_receipt_catalog_generation_fingerprint
  :  measurement_receipt_snapshot
  -> string

val measurement_receipt_catalog_evidence_sha256 : measurement_receipt_snapshot -> string

(** Encode one immutable receipt using the sole current durable schema. The
    integrity digest detects corruption; it is not an authenticity signature. *)
val measurement_receipt_snapshot_to_string : measurement_receipt_snapshot -> string

(** Decode only the current complete schema. Missing, extra, legacy, and
    internally inconsistent evidence fails closed. *)
val measurement_receipt_snapshot_of_string
  :  string
  -> (measurement_receipt_snapshot, measurement_receipt_snapshot_decode_error) result

val measurement_receipt_snapshot_decode_error_to_string
  :  measurement_receipt_snapshot_decode_error
  -> string

(** Classify durable callback evidence for one operation. A first snapshot must
    be the committed dispatch intent; only a later terminal snapshot advances
    it. Equal evidence is an idempotent replay. Intermediate live observations
    are not durable callback boundaries and therefore conflict. *)
val classify_measurement_receipt_transition
  :  previous:measurement_receipt_snapshot option
  -> incoming:measurement_receipt_snapshot
  -> measurement_receipt_transition

val target_selection_error_disposition
  :  target_selection_error
  -> candidate_rejection_disposition

val admission_error_disposition : admission_error -> candidate_rejection_disposition
val candidate_rejection_identity : candidate_rejection_receipt -> flow_candidate_identity
val candidate_rejection_visit : candidate_rejection_receipt -> flow_candidate_visit

val candidate_rejection_measurement_dispatch_fact
  :  candidate_rejection_receipt
  -> measurement_dispatch_fact

val candidate_rejection_measurement_outcome
  :  candidate_rejection_receipt
  -> measurement_outcome

val candidate_rejection_disposition
  :  candidate_rejection_receipt
  -> candidate_rejection_disposition

val candidate_rejection_reason : candidate_rejection_receipt -> string
(** Stable one-line reason from the receipt's original typed selection or
    admission error. This retains the cause hidden by the coarser disposition
    without exposing credentials or provider response bodies. *)

type flow_evidence = private
  { flow_id : flow_id
  ; declared_candidate_snapshot : flow_candidate_identity list
  ; candidate_visit_count : candidate_visit_count
  ; measurements : measurement_receipt_snapshot list
  ; admissions : candidate_admission list
  ; attempts : flow_attempt_snapshot list
  ; advances : flow_advance_receipt list
  }

val flow_success_candidate : flow_success -> flow_attempt_receipt
val flow_success_output : flow_success -> success
val flow_success_evidence : flow_success -> flow_evidence

type ('accepted, 'rejection) semantic_verdict =
  | Accept of 'accepted
  | Reject_and_advance of 'rejection

type 'rejection semantic_rejection_receipt = private
  { transport_success : flow_success
  ; rejection : 'rejection
  }

type 'rejection semantic_rejection_trace = private
  { first : 'rejection semantic_rejection_receipt
  ; rest : 'rejection semantic_rejection_receipt list
  }

type ('accepted, 'rejection) validated_flow_success = private
  { accepted : 'accepted
  ; transport_success : flow_success
  ; prior_rejections : 'rejection semantic_rejection_receipt list
  }

type flow_candidate_failure =
  | Flow_candidate_rejected of candidate_rejection_receipt
  | Flow_candidate_execution_failed of
      { candidate : flow_attempt_receipt
      ; cause : execution_error
      }

type 'callback_error flow_execution_error =
  | Flow_attempt_already_started of flow_evidence
  | Flow_attempt_start_failed of
      { candidate : flow_candidate_visit
      ; cause : start_attempt_error
      ; evidence : flow_evidence
      }
  | Flow_measurement_start_failed of
      { candidate : flow_candidate_visit
      ; cause : measurement_start_error
      ; evidence : flow_evidence
      }
  | Flow_before_measurement_dispatch_callback_failed of
      { measurement : flow_measurement_receipt
      ; cause : 'callback_error
      ; evidence : flow_evidence
      }
  | Flow_measurement_terminal_callback_failed of
      { measurement : flow_measurement_receipt
      ; cause : 'callback_error
      ; evidence : flow_evidence
      }
  | Flow_before_dispatch_callback_failed of
      { candidate : flow_attempt_receipt
      ; cause : 'callback_error
      ; evidence : flow_evidence
      }
  | Flow_before_advance_callback_failed of
      { failed : flow_candidate_failure
      ; next : flow_candidate_visit
      ; cause : 'callback_error
      ; evidence : flow_evidence
      }
  | Flow_candidates_exhausted of
      { rejection : candidate_rejection_receipt
      ; evidence : flow_evidence
      }
  | Flow_exact_execution_failed of
      { candidate : flow_attempt_receipt
      ; cause : execution_error
      ; evidence : flow_evidence
      }

type ('callback_error, 'rejection) validated_flow_error =
  | Flow_execution_terminal of
      { cause : 'callback_error flow_execution_error
      ; prior_rejections : 'rejection semantic_rejection_receipt list
      }
  | Flow_semantic_candidates_exhausted of
      { rejections : 'rejection semantic_rejection_trace
      ; evidence : flow_evidence
      }

type flow_execution_terminal_kind =
  | Advanceable_candidates_exhausted
      (** The final candidate failed in the same typed way that would have
          advanced to another frozen candidate, or was rejected before
          generation. The declared candidate sequence is exhausted. Every
          failure of the provider or its answer is this kind, including a
          request whose result is unknown. *)
  | Non_advanceable_terminal
      (** masc itself failed, so the flow stops: a replayed flow, a
          bookkeeping callback, or an identity it could not allocate. No
          execution failure is this kind. *)

val flow_execution_terminal_kind
  :  'callback_error flow_execution_error
  -> flow_execution_terminal_kind
(** Classify why a terminal flow could not continue. This reuses the exact
    typed advancement rule used between candidates; callers never recover the
    distinction from an error string or receipt phase. *)

type flow_binding_standing =
  | Every_binding_resting
  | Not_every_binding_resting

val flow_execution_binding_standing
  :  'callback_error flow_execution_error
  -> flow_binding_standing
(** [Every_binding_resting] only when the flow ended on an execution failure
    and every candidate it visited failed on a refusal of its binding's
    standing: a rate limit or quota spent ([Rate_limited], [Hard_quota]), a
    full capacity or upstream 5xx outage ([Overloaded], [Server_error],
    [Capacity_exhausted]), an account that cannot pay ([Payment_required]), or
    a network or timeout failure before the generation request was dispatched
    ([No_generation_dispatch]). A candidate passed over because every seat of
    its endpoint was held ([Seats_full]) counts the same: it was not asked, and
    its binding was busy. Such a failure says nothing about the input, so the
    same input can be served once a binding frees or the network returns. Any
    other rejection before dispatch, an input-sized or input-shaped refusal, an
    unusable answer, an unknown effect, or a network failure after the dispatch
    started makes it [Not_every_binding_resting]. A flow never ends on a
    passed-over candidate: when every remaining endpoint is full it waits for a
    seat ({!execute_flow_once}).
    This is narrower than {!flow_execution_terminal_kind}, which admits any
    failure a successor might serve. *)

(** {2 Error renderers}

    One-line text renderings of the exact-output error family, for logs and
    operator-facing lines only. No caller may branch on these strings; the
    typed values stay the only control-flow input. Every renderer matches
    exhaustively, so a new constructor is a compile error in AGENT_CORE rather
    than a payload a consumer drops behind [_]. Numeric fields (token counts,
    unix seconds, HTTP status) are always printed: they are what separates a
    local capacity refusal from a provider failure. Execution-failure
    transport errors are rendered by their typed kind, never by their message
    or free-form string fields in the kind, because those can echo request
    material. Known stop-reason labels and numeric diagnostic fields are
    retained. A raw provider body is rendered by the caller-supplied
    [raw_response_to_string]: {!raw_response_sha256_to_string}
    prints only its sha256, and a consumer that owns a redactor may print a
    redacted excerpt instead. *)

(** e.g. ["capacity evidence expired (now=1700000100 expires_at=1700000000)"]. *)
val token_capacity_rejection_to_string : token_capacity_rejection -> string

(** e.g. ["context window exceeded (input=9000 reserved_output=2000 max_context=8192)"]. *)
val input_capacity_disposition_to_string : input_capacity_disposition -> string

val candidate_rejection_disposition_to_string : candidate_rejection_disposition -> string

(** e.g. ["provider refused (http_status=429 refusal=rate_limited)"],
    ["completion failed (network_error:dns_failure, not sent)"]. *)
val execution_error_cause_to_string : execution_error_cause -> string

(** ["raw_response_sha256=<sha|none>"]: the body's digest, never its text. *)
val raw_response_sha256_to_string : raw_response option -> string

(** ["call_id=... cause=... <raw_response_to_string raw_response>"]. *)
val execution_error_to_string
  :  raw_response_to_string:(raw_response option -> string)
  -> execution_error
  -> string

val start_attempt_error_to_string : start_attempt_error -> string
val measurement_start_error_to_string : measurement_start_error -> string

(** ["slot=<candidate id> <disposition> cause=<typed reason>"]: the coarse
    disposition with its numbers and the original typed selection or
    admission error ({!candidate_rejection_reason}). *)
val candidate_rejection_to_string : candidate_rejection_receipt -> string

(** Attempts and advances the flow recorded, one clause per visit
    (["slot=... call_id=..."], ["advance=a->b kind=..."]). *)
val flow_evidence_to_string : flow_evidence -> string

(** One line for any terminal flow error: a static label
    (["candidates_exhausted: "], ["execution_failed: "], ...), the payload the
    branch carries, and the flow journey (["; flow=[...]"]). The callback
    error type belongs to the caller, so the caller supplies its renderer and
    the callback arms keep their cause. The raw provider body of an execution
    failure goes through [raw_response_to_string]. *)
val flow_execution_error_to_string
  :  callback_error_to_string:('callback_error -> string)
  -> raw_response_to_string:(raw_response option -> string)
  -> 'callback_error flow_execution_error
  -> string

(** Whether any candidate the flow reached began its one outward completion
    (generation) dispatch. It answers for the whole walk: a candidate that
    dispatched and then failed over to its successor counts, and so does the
    attempt that ended the flow, because every attempt the evidence holds is
    its latest published copy. A token-count measurement is a separate
    outward call and is not counted here; its fact is on
    [measurement_receipt_snapshot]. This does not claim provider acceptance,
    response receipt, billing or retryability. *)
val flow_evidence_generation_dispatch : flow_evidence -> generation_dispatch_fact

(** Point-in-time evidence for one affine declared-order flow. The candidate
    snapshot is frozen exactly as supplied by the caller. Progress contains only
    candidates reached so far and remains queryable after cancellation. *)
val flow_attempt_evidence : flow_attempt -> flow_evidence

(** The seats of [admitted]'s endpoint, for a caller that chooses among
    several slots before it runs a flow on one: take a seat with
    {!Provider_admission.take_first_seat} and hand it to
    {!execute_flow_once} as [seat]. A wait for it queues as
    [admission_class], which should be the flow's. [Error] is the target's
    frozen credential outcome; a flow on that target is rejected with it
    before it takes a seat. *)
val target_seats
  :  admission_class:Admission_class.t
  -> admitted_target
  -> (Provider_admission.seat_source, target_selection_error) result

(** Execute one affine declared-order flow with caller-owned pure semantic
    validation. AGENT_CORE invokes [validate] exactly once after each successful
    candidate transport. [Reject_and_advance] preserves the opaque evidence and
    moves directly to the predetermined successor without using [before_advance].
    Every candidate performs at most one generation POST. A final semantic
    rejection returns a typed nonempty exhaustion trace. AGENT_CORE performs no domain
    durable commit, recovery, retirement, or preference update.

    Each candidate measures and sends under one seat of its endpoint
    ({!Provider_admission.take_first_seat_seq}). Later seat sources are
    resolved only as far as needed. A candidate whose endpoint is
    full is rejected as [Seats_full], without dispatch, when a later
    candidate gives a seat first; the flow then runs on that later
    candidate. When every remaining endpoint is full the flow waits on all
    of them with no deadline. The body deadline of each request counts
    from its dispatch, not from the wait.

    [seat] is a seat the caller already took for the first candidate, from
    {!target_seats} of that candidate's target. The first candidate measures
    and sends under it and takes no other; later candidates take theirs as
    above. The flow returns the seat when it ends, used or not. A seat the
    first candidate's endpoint did not give is returned and raises
    [Invalid_argument] before any callback or request. *)
val execute_flow_once
  :  ?seat:Provider_admission.seat
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> clock:_ Eio.Time.clock
  -> before_measurement_dispatch:
       (flow_measurement_receipt -> (unit, 'callback_error) result)
  -> on_measurement_terminal:(flow_measurement_receipt -> (unit, 'callback_error) result)
  -> before_dispatch:(flow_attempt_receipt -> (unit, 'callback_error) result)
  -> before_advance:
       (failed:flow_candidate_failure
        -> next:flow_candidate_visit
        -> (unit, 'callback_error) result)
  -> validate:(flow_success -> ('accepted, 'rejection) semantic_verdict)
  -> flow_attempt
  -> ( ('accepted, 'rejection) validated_flow_success
       , ('callback_error, 'rejection) validated_flow_error )
       result

type responses_uncertainty =
  | Response_headers_unobserved
  | Response_informational
  | Response_non_success_status
  | Response_accepted_for_processing
  | Response_partial_content
  | Response_lifecycle_unobserved
  | Response_queued
  | Response_in_progress
  | Response_status_unrecognized
  | Response_envelope_ambiguous
  | Response_json_unreadable
  | Response_refusal_on_success_status

type 'rejection unresolved_responses = private
  { candidate : flow_attempt_receipt
  ; observation : generation_receipt_snapshot
  ; reason : responses_uncertainty
  ; execution_error : execution_error option
      (** The execution failure returned by the candidate, when one was
          returned. [None] is not evidence of remote completion. *)
  ; evidence : flow_evidence
  ; prior_rejections : 'rejection semantic_rejection_receipt list
  }

type ('accepted, 'rejection, 'callback_error) guarded_flow_result =
  | Guarded_finished of
      ( ('accepted, 'rejection) validated_flow_success
      , ('callback_error, 'rejection) validated_flow_error ) result
  | Guarded_unresolved of 'rejection unresolved_responses

val execute_flow_once_guarded
  :  ?seat:Provider_admission.seat
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> clock:_ Eio.Time.clock
  -> before_measurement_dispatch:
       (flow_measurement_receipt -> (unit, 'callback_error) result)
  -> on_measurement_terminal:(flow_measurement_receipt -> (unit, 'callback_error) result)
  -> before_dispatch:(flow_attempt_receipt -> (unit, 'callback_error) result)
  -> before_advance:
       (failed:flow_candidate_failure
        -> next:flow_candidate_visit
        -> (unit, 'callback_error) result)
  -> validate:(flow_success -> ('accepted, 'rejection) semantic_verdict)
  -> flow_attempt
  -> ('accepted, 'rejection, 'callback_error) guarded_flow_result
(** On a dispatched Responses attempt, stop before semantic validation or a
    successor when headers are absent, informational, non-2xx, 202 Accepted,
    or 206 Partial Content; when another 2xx response has no usable lifecycle
    observation, is queued/in progress, has
    an unrecognized status, or has an ambiguous/unreadable envelope; or when
    its execution error describes a refusal despite the observed 2xx status.
    A non-2xx status alone does not prove that an intermediary did not forward
    the request. Even an actual 429 is held here until a caller has a trusted
    refusal contract or other sufficient proof. Other codecs retain
    [execute_flow_once] behavior. Classification binds one immutable snapshot
    to the execution result of that same attempt after admission finishes.
    The result is in memory only: the caller must durably bind an unresolved
    result to the original request before it can safely suppress later wakes.
    No lifecycle observation alone proves remote termination. Cancellation
    still propagates. [seat] is as in {!execute_flow_once}. *)

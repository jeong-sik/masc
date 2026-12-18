(** Provider reasoning/thinking dialect semantics.

    {!Capabilities.thinking_control_format} describes the request wire field
    used to toggle thinking. This module keeps the adjacent semantics in one
    typed record: default toggle state, effort aliases, sampling interactions,
    and history replay policy.

    The intent is to keep provider policy in AGENT_CORE while letting downstream
    agent runtimes decide how to surface or pause around reasoning events.

    @since 0.207.0 *)

type toggle_default =
  | Enabled
  | Disabled
  | Provider_default

type toggle_wire =
  | No_toggle
  | Thinking_object of { includes_reasoning_effort : bool }
  | Thinking_object_adaptive
  | Thinking_object_only
  | Chat_template_kwargs
  | Chat_template_token
  | Ollama_think
  | Reasoning_effort
  | Reasoning_enabled
  | Anthropic_thinking
  | Gemini_thinking_config

type effort_alias_policy =
  | Preserve_effort
  | Deepseek_high_or_max
  | Deepseek_low_high_or_max

type sampling_policy =
  { ignored_always : Capabilities.sampling_parameter list
  ; ignored_when_thinking : Capabilities.sampling_parameter list
  }

(** The reasoning-replay vocabulary is the leaf
    {!Reasoning_replay_contract} one, re-exported here as a type equation
    rather than restated. There is no dialect-level synonym set and therefore
    no dialect-to-contract translation table to keep in sync: a new policy is
    added in exactly one module and every consumer sees the same constructor. *)
type replay_policy = Reasoning_replay_contract.replay_policy =
  | No_replay
  | Tool_call_assistant_messages_all_history
  | Tool_call_assistant_messages_latest_user_turn
  | All_assistant_messages
  | Provider_opaque_state

type streaming_reasoning = Reasoning_replay_contract.streaming_reasoning =
  | No_streaming_reasoning
  | Delta_field of string
  | Delta_field_either of
      { replayed : string
      ; also_read : string
      }
  | Delta_field_and_details of string
  | Template_parser

type output_wire = Reasoning_replay_contract.output_wire =
  | No_output_control
  | Reasoning_split

(** OpenAI-compatible request envelope selected by the typed HTTP codec. *)
type openai_request_wire =
  | Chat_completions
  | Responses

(** Concrete wire location that satisfied an explicit
    [enable_thinking = Some true] request. *)
type explicit_enable_encoding =
  | Request_control_field
  | Chat_template_system_token

type explicit_enable_receipt =
  | Explicit_enable_not_requested
  | Explicit_enable_encoded of explicit_enable_encoding
  | Explicit_enable_not_encoded
  | Explicit_enable_satisfied_by_default
  (** The declared categorical wire already reasons when depth is omitted;
      no activation field was encoded. *)

(** Immutable request-control projection. [fields] are the exact JSON members
    for the selected OpenAI-compatible envelope; the receipts are derived in
    the same exhaustive dialect branch, so admission cannot claim an encoding
    that the serializer does not own. *)
type request_control_artifact =
  { fields : (string * Yojson.Safe.t) list
  ; explicit_enable_receipt : explicit_enable_receipt
  }

type request_control_rejection =
  | Reasoning_effort_unsupported
  | Reasoning_effort_value_unsupported of Reasoning_effort.t

val request_control_rejection_to_message : request_control_rejection -> string

type t =
  { toggle_default : toggle_default
  ; toggle_wire : toggle_wire
  ; preserve_wire : Capabilities.preserve_thinking_control_format
  ; effort_alias_policy : effort_alias_policy
  ; sampling_policy : sampling_policy
  ; replay_policy : replay_policy
  ; streaming : streaming_reasoning
  ; output_wire : output_wire
  ; content_carrier : Reasoning_replay_contract.content_carrier
  }

val default : t
val of_capabilities : Capabilities.capabilities -> t

(** Request-local dialect: the capability base, then the [preserve_thinking]
    knob, then the declared clear-thinking replay gate, then the transport
    override. *)
val for_provider_config : Provider_config.t -> t

val replay_contract : t -> Reasoning_replay_contract.t

(** Declared rotation rule for [dialect], derived from its typed wire facts
    only. See {!Reasoning_replay_contract.rotation_policy}. *)
val rotation_policy : t -> Reasoning_replay_contract.rotation_policy

(** Declared scope of selected reasoning the [dialect]'s wire requires back,
    derived from its typed wire facts only. See
    {!Reasoning_replay_contract.replay_obligation}. *)
val replay_obligation : t -> Reasoning_replay_contract.replay_obligation

(** Provenance stamped on a response produced by [config]. Derived from the
    stable provider/model/transport shape, so request-local knobs never change
    the identity of an already-produced artifact. *)
val reasoning_source_for_provider_config
  :  Provider_config.t
  -> (Types.Reasoning_source.t, string) result

(** Everything the reasoning-replay path needs for one request, resolved once.

    Provider identity is consulted while building this record and nowhere
    downstream: the projection, the serializer and the request builder read
    [target], [contract] and [rotation] instead of re-deriving a provider kind,
    an endpoint, or a model name. *)
type replay_capability =
  { target : Types.Reasoning_source.t
    (** Provenance this request replays into, and the stamp its own response
        carries. *)
  ; contract : Reasoning_replay_contract.t
    (** Request-local replay/streaming/output contract. *)
  ; rotation : Reasoning_replay_contract.rotation_policy
    (** What a stored artifact from a different source may still do. *)
  }

(** [tools_present] describes the effective outgoing tools array after any
    tool-choice suppression. Omission describes a request without tools. It
    changes selection only; the stable producing-source stamp is unchanged.
    Responses retains exact source rotation even when plaintext is explicitly
    admitted, because the same envelope may carry endpoint-bound opaque state. *)
val replay_capability_for_provider_config
  :  ?tools_present:bool
  -> Provider_config.t
  -> (replay_capability, string) result

val with_preserve_thinking : preserve_thinking:bool option -> t -> t
val thinking_enabled : enable_thinking:bool option -> bool

val ignores_sampling_param
  :  t
  -> enable_thinking:bool option
  -> Capabilities.sampling_parameter
  -> bool

(** Canonical OpenAI-compatible thinking-control request artifact for a dialect.

    This is the single source of truth for both request-body fields and typed
    admission receipts. The low-level [Provider_config]-based builder, the
    high-level Agent API builder, the Responses builder, and Complete preflight
    all consume projections of this artifact, so none of them passes a
    member the others would not encode.

    A dialect whose [preserve_wire] is [Thinking_object_clear_thinking] carries
    [thinking.clear_thinking = not p] for a declared [preserve_thinking = Some p]
    and no member for an undeclared one: its replay then keeps every assistant
    message as sent, so whichever default the endpoint applies agrees with the
    request. On that wire a row without a toggle wire of its own
    writes an explicit enable as [thinking.type = "enabled"] in the same
    object, and its receipt is [Explicit_enable_not_encoded]: such a row is
    admitted by [supports_reasoning], not by a toggle it does not declare. An
    omitted toggle leaves [thinking.type] absent and uses the declared enabled
    default. Only the typed wire participates, never a provider identity.

    On the categorical wire ([toggle_wire = Reasoning_effort]) an explicit
    [enable_thinking = Some false] is rendered as [reasoning_effort = "none"]
    in place of the caller's effort ({!Reasoning_effort.under_explicit_toggle});
    that wire has no other off switch. *)
val request_control_fields
  :  openai_request_wire
  -> t
  -> enable_thinking:bool option
  -> preserve_thinking:bool option
  -> reasoning_effort:Reasoning_effort.t option
  -> unit
  -> (request_control_artifact, request_control_rejection) result

(** Normalize a typed caller effort for a provider dialect. *)
val normalize_effort_value : t -> Reasoning_effort.t -> string option

val sampling_params_ignored_when_thinking : t -> Capabilities.sampling_parameter list

(** Whether an assistant reasoning side-channel should be replayed into a
    subsequent request based on message shape. [assistant_had_tool_call] is
    intentionally explicit: DeepSeek-style thinking requires replay after tool
    calls but can drop reasoning between plain user turns. Position-sensitive
    policies are finalized by {!Reasoning_history_projection} from the typed
    {!replay_contract}; request-tools selection is resolved by
    {!replay_capability_for_provider_config}. This function reports only shape
    eligibility, not the final request decision. *)
val should_replay_reasoning : t -> assistant_had_tool_call:bool -> bool

val requires_reasoning_replay_on_tool_call : t -> bool
val toggle_wire_to_string : toggle_wire -> string
val replay_policy_to_string : replay_policy -> string

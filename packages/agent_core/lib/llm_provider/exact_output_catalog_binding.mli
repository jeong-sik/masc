type exact_binding_error =
  | Provider_missing
      (** No provider entry in the catalog has the id passed as
          [~provider_ref]. *)
  | Model_missing of Model_catalog.provider_entry
      (** No model entry of that provider declares the id passed as
          [~model_id]. Exact binding is identity-based, not prefix-based:
          the whole id must match. The payload is the provider entry that
          was found: a target whose deployment declares its model binds to
          that row. *)

type endpoint_error =
  | Malformed_base_url
  | Base_url_userinfo_not_allowed
  | Base_url_query_not_allowed
  | Base_url_fragment_not_allowed
  | Invalid_request_path
  | Unsupported_gemini_request_path
  | Invalid_gemini_model_path

val has_control : string -> bool
val validate_base_url : string -> (unit, endpoint_error) result

val validate_request_path
  :  kind:Provider_config.provider_kind
  -> string
  -> (unit, endpoint_error) result

val validate_model_path
  :  Provider_config.provider_kind
  -> string
  -> (unit, endpoint_error) result

val target_string_field
  :  target_label:string
  -> field:string
  -> Otoml.t
  -> (string, string) result

val target_float_field
  :  target_label:string
  -> field:string
  -> Otoml.t
  -> (float option, string) result

val target_bool_field
  :  target_label:string
  -> field:string
  -> Otoml.t
  -> (bool option, string) result

val validate_timeout
  :  target_label:string
  -> field:string
  -> float option
  -> (unit, string) result

val resolve_exact
  :  catalog:Model_catalog.t
  -> provider_ref:string
  -> model_id:string
  -> ( Model_catalog.provider_entry * Model_catalog.model_entry
       , exact_binding_error )
       result
(** Exact identity binding reads only rows owned by [catalog], whose strict
    constructor has rejected duplicate identities. The provider is found by
    [provider.id = provider_ref]. Its scoped rows precede bare rows only when
    the provider declares [serves_bare_models]. Model IDs compare whole with
    ASCII case folding; family-prefix hits never admit a target.
    Callers holding a display or api_name (the label a gateway
    shows) must not pass it here; resolve that label to the catalog id
    first. Fails with {!Provider_missing} or {!Model_missing}. *)

val compare_model_entries : Model_catalog.model_entry -> Model_catalog.model_entry -> int
val bool_string : bool -> string
val option_int : int option -> string
val task_string : Capabilities.task option -> string

val anthropic_thinking_control_string
  :  Capabilities.anthropic_thinking_control option
  -> string

val target_model_admitted : Capabilities.capabilities -> model_id:string -> bool
(** Whether the model may serve an exact request at all: [true] when the
    capability row declares no [supported_models] list at all, otherwise
    [true] only when [model_id] appears in it. Admission turns a [false]
    here into {!Exact_output_ready_admission.wire_admission_error.Unsupported_target_model}.
    Compare ids against this function, never against an api_name. *)

val catalog_anthropic_thinking_control
  :  Capability_vocab.anthropic_thinking_control option
  -> Capabilities.anthropic_thinking_control option

val capabilities_of_catalog_binding
  :  ?wire:Provider_config.provider_kind
  -> ?request_path:string
  -> Model_catalog.provider_entry
  -> Model_catalog.model_entry
  -> Capabilities.capabilities
(** A bare model row uses only its own base, like ordinary capability lookup.
    Provider and binding-wire bases apply only to provider-scoped rows.
    [wire] is the provider wire the caller's binding reaches. A provider row
    can name a different capability base per wire
    ([[providers]] capabilities_base_by_identity_kind), and only a binding
    knows which one this deployment speaks. Omitting it keeps the row's own
    base. [request_path] defaults to the declared provider route. It distinguishes
    Chat and Responses when projecting initial-System replay for a bare row. *)

val anthropic_thinking_control_of_model
  :  Model_catalog.model_entry
  -> Capabilities.anthropic_thinking_control option

val functional_capability_projection
  :  Capabilities.capabilities
  -> anthropic_thinking_control:Capabilities.anthropic_thinking_control option
  -> string list

(** Fine-grained error domains using polymorphic variants.

    Each domain constrains which errors a function can produce,
    eliminating defensive [| _ -> assert false] patterns.

    Usage:
    {[
      (* Provider function: only produces provider errors

    @stability Internal
    @since 0.93.1 *)
      val create_message : ... -> (api_response, [> provider_error]) result

      (* Callers only handle relevant variants *)
      match result with
      | Error (`Rate_limited (retry_after, _message)) -> retry retry_after
      | Error (`Auth_error msg) -> fail msg
      | Ok response -> ...
    ]}
*)

(** {1 Provider errors} *)

type provider_error =
  [ `Rate_limited of float option * string (** retry_after seconds, message *)
  | `Hard_quota of string * float option * string
    (** provider, retry_after seconds, detail. Hard account/billing quota
        exhaustion — distinct from [`Rate_limited] and never retryable. *)
  | `Auth_error of string
  | `Authorization_error of string
  | `Server_error of int * string (** status, message *)
  | `Provider_server_error of string * int * bool * string
    (** provider, status code, transient flag, detail. Preserves the
        provider-owned [transient] retryability verdict across roundtrips. *)
  | `Provider_unavailable of string * string
    (** provider, detail. Distinct from [`Network_error] and non-retryable,
        matching {!Llm_provider.Error.is_retryable}. *)
  | `Network_error of string option * Llm_provider.Http_client.network_error_kind * string
    (** provider (when a provider error carried it), typed network failure
        kind, detail. Retryability follows
        {!Llm_provider.Http_client.network_error_kind_is_non_retryable}. *)
  | `Connect_failed of string option * Llm_provider.Http_client.network_error_kind * string
    (** The connection did not open, so the request was not sent: provider
        (when a provider error carried it), kind, detail. Converts back to the
        [Retry] or provider [Connect_failed] it came from. *)
  | `Empty_completion of string * Llm_provider.Types.stop_reason * string
    (** Provider, typed stop reason and detail; never flattened to a network
        error or invalid request. Same-attempt retry remains refused. *)
  | `Provider_timeout of Llm_provider.Http_client.timeout_phase option * string
  | `Streaming_timeout of
      Llm_provider.Http_client.timeout_phase * string * string option
    (** phase, message, and the provider that stalled when one is known.
            [None] is an API-level timeout, which has no provider to name; it
            converts back to an API error rather than a provider error wearing a
            placeholder name. *)
  | `Overloaded
  | `Invalid_request of Llm_provider.Retry.invalid_request_reason * string
    (** Typed reason first, mirroring [`Input_capacity]: a request refused for a
            declared body-size limit stays distinguishable from a JSON parse
            failure. *)
  | `Not_found of string
  | `Context_overflow of string * int option
  | `Input_capacity of
      Llm_provider.Retry.input_capacity_reason
      * Llm_provider.Serving_constraint.t
      * string
  | `Provider_wire_error of
      string
      * Llm_provider.Http_client.provider_wire_format
      * Llm_provider.Http_client.provider_wire_error_kind
      * string
    (** provider, wire format, wire failure kind, detail *)
  | `Provider_reported_error of string * string option * string
    (** provider, provider-owned subtype, detail *)
  | `Payment_required of int * float option * string
    (** HTTP 402 — hard billing/quota exhaustion, distinct from
        [`Invalid_request]. Always non-retryable. *)
  ]

(** {1 Tool errors} *)

type tool_error =
  [ `Tool_exec_failed of string * string (** tool_name, detail *)
  | `Tool_timeout of string * float (** tool_name, elapsed *)
  ]

(** {1 Agent errors} *)

type agent_error =
  [ `Input_required of string * string (** request_id, question *)
  | `Hook_execution_failed of string * string * string option * string option * string
    (** hook_name, typed-stage projection, tool_name, tool_use_id, detail *)
  | `Terminal_tool_effect_failed of string * Error.closed_terminal_effect * string
    (** tool_use_id, effect disposition, detail *)
  | `Terminal_tool_durability_failed of
      Tool_contract.Invocation.t * Error.closed_terminal_effect * string
    (** exact invocation, effect disposition, detail *)
  | `Unrecognized_stop_reason of string
  | `Tool_round_limit_exceeded of int * int
    (** rounds executed, declared ceiling. The run kept continuing after tool
        execution past the ceiling its config declared. Reported instead of a
        quiet stop so a truncated run is never mistaken for a finished one. *)
  ]

(** {1 Infrastructure errors} *)

type config_error =
  [ `Missing_env_var of string
  | `Unsupported_provider of string
  | `Credential_unavailable of string * Error.credential_carrier
  | `Invalid_config of string * string (** field, detail *)
  | `Sensitive_value_in_config of string (** detail *)
  ]

type mcp_error =
  [ `Mcp_server_start_failed of string * string (** command, detail *)
  | `Mcp_init_failed of string
  | `Mcp_tool_list_failed of string
  | `Mcp_tool_call_failed of string * string (** tool_name, detail *)
  | `Mcp_http_failed of string * string (** url, detail *)
  ]

(** {1 Union type} *)

type core_error_poly =
  [ provider_error
  | tool_error
  | agent_error
  | config_error
  | mcp_error
  | `Serialization of string
  | `Io of string
  | `Orchestration of string
  | `Media of History.media_error
  | `Internal of string
  ]

(** {1 Error with context}

    Inspired by moonpool's [Exn_bt.t] pattern: bundle errors with
    execution context (pipeline stage, backtrace) for debuggability.
    Polymorphic variants are lightweight but lose context — this
    compensates. *)

type error_ctx =
  { error : core_error_poly
  ; stage : string option (** pipeline stage where error occurred *)
  ; backtrace : string option (** Printexc.get_backtrace snapshot *)
  }

(** Wrap an error with pipeline stage context. *)
val with_stage : string -> core_error_poly -> error_ctx

(** {1 Conversion} *)

val of_core_error : Error.t -> core_error_poly
val to_core_error : core_error_poly -> Error.t
val to_string : [< core_error_poly ] -> string
val is_retryable : [< core_error_poly ] -> bool

(** Context-aware to_string: includes stage if present. *)
val ctx_to_string : error_ctx -> string

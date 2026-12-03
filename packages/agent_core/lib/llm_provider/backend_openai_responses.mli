(** OpenAI Responses API request/response codec.

    This module is intentionally separate from {!Backend_openai_parse} and
    {!Backend_openai_request}: Responses uses ordered [output] / [input] items,
    while Chat Completions uses [choices[].message]. Mixing the two wire
    contracts is what breaks reasoning/tool round trips. *)
(** [tools_present] is the effective outgoing tools-array presence. Omission
    describes a request without tools; sizing callers must pass the same fact
    as serialization. *)
val project_history
  :  ?tools_present:bool
  -> Provider_config.t
  -> 'source Types.message_with list
  -> ('source Reasoning_history_projection.projection, Reasoning_history_projection.error) result
(** The history this codec will actually serialize: plaintext Thinking and opaque
    Responses reasoning are supported carriers. The declared replay policy still
    decides which may be sent (OpenAI opaque-only excludes plaintext). Other
    reasoning blocks it cannot
    carry, and blocks the config's replay policy excludes, are already gone.

    Exported so a caller that must size a request before building it asks the
    same function the wire does, rather than keeping a second opinion about
    which blocks survive. Pure — the diagnostic [observe] belongs to whoever
    dispatches. *)


(** Message metadata key used to replay OpenAI Responses assistant
    ["phase"] values on stateless manual replay. Accepted values are
    ["commentary"] and ["final_answer"]. *)
val response_phase_metadata_key : string

type response_phase =
  | Commentary
  | Final_answer

val response_phase_metadata : response_phase -> string * Yojson.Safe.t

type request_artifact

val request_json : request_artifact -> Yojson.Safe.t
(** The request tree. {!Complete_common} writes the wire bytes from it once,
    with any streaming fields, so no caller encodes and parses it again. *)

val request_payload : request_artifact -> string
(** [Yojson.Safe.to_string] of {!request_json}, encoded on every call. *)
val request_output_token_receipt : request_artifact -> Types.output_token_receipt

val build_request_artifact
  :  ?stream:bool
  -> config:Provider_config.t
  -> messages:Types.message list
  -> ?tools:Yojson.Safe.t list
  -> unit
  -> request_artifact

val build_request
  :  ?stream:bool
  -> config:Provider_config.t
  -> messages:Types.message list
  -> ?tools:Yojson.Safe.t list
  -> unit
  -> string

(** The status field and error envelope observed in the same JSON parse as the
    canonical response or parse failure. [Ambiguous_envelope] includes missing,
    non-string or repeated status fields and any present non-null or repeated
    error field. No observation alone proves that a remote execution terminated. *)
type lifecycle_observation =
  | Observed_status of Responses_stop_reason.status
  | Ambiguous_envelope
  | Unreadable_json

type parsed_response = private
  { response : Types.api_response
  ; lifecycle : lifecycle_observation
  }

type parse_error = private
  { detail : string
  ; lifecycle : lifecycle_observation
  }

(** Parse a Responses API JSON response into AGENT_CORE canonical content blocks
    and retain the original lifecycle observation separately from its stop
    reason, which can be changed by a refusal item. Parsing failures also keep
    the lifecycle observation when the JSON was readable; an unreadable JSON
    body has [Unreadable_json]. These are provider observations, not proof of a
    remote terminal or authority to dispatch another request.

    Full reasoning text becomes {!Types.Thinking}, with summary as fallback.
    Nonblank encrypted reasoning preserves the complete opaque item instead.
    Function call items become
    {!Types.ToolUse} with [ToolUse.id = call_id], so existing tool execution can
    correlate outputs via [function_call_output.call_id].

    [on_terminal] receives a uniquely identified native terminal before output
    materialization, including when the output itself cannot be decoded. *)
val parse_response_with_json : ?on_terminal:(unit -> unit) -> string ->
  (Yojson.Safe.t * parsed_response, parse_error) result
val parse_response_result : string -> (parsed_response, parse_error) result

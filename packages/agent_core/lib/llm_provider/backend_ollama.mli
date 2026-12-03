(** Ollama native API backend.

    Builds requests for [/api/chat] endpoint with [think] parameter
    except for Gemma 4 chat-template thinking, and parses native API responses.

    @since 0.113.0 *)
(** [tools_present] is the effective outgoing tools-array presence. Omission
    describes a request without tools; sizing callers must pass the same fact
    as serialization. *)
val project_history
  :  ?tools_present:bool
  -> Provider_config.t
  -> 'source Types.message_with list
  -> ('source Reasoning_history_projection.projection, Reasoning_history_projection.error) result
(** The history this codec will actually serialize: reasoning blocks it cannot
    carry, and blocks the config's replay policy excludes, are already gone.

    Exported so a caller that must size a request before building it asks the
    same function the wire does, rather than keeping a second opinion about
    which blocks survive. Pure — the diagnostic [observe] belongs to whoever
    dispatches. *)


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

(** {!build_request_artifact} returning refusals (unsupported media carriers,
    missing capabilities, invalid reasoning effort or [num_ctx]) as typed
    [Error] values rather than raising [Invalid_argument]. *)
val build_request_artifact_result
  :  ?stream:bool
  -> config:Provider_config.t
  -> messages:Types.message list
  -> ?tools:Yojson.Safe.t list
  -> unit
  -> (request_artifact, string) result

val build_request
  :  ?stream:bool
  -> config:Provider_config.t
  -> messages:Types.message list
  -> ?tools:Yojson.Safe.t list
  -> unit
  -> string

type response_error =
  | Unfinished_response
  | Malformed_response of string
  | Provider_error of { detail : string; error_type : string option }

val response_error_message : response_error -> string
val parse_ollama_response_with_json :
  ?content_inline_reasoning:Capabilities.content_inline_reasoning -> string ->
  (Yojson.Safe.t * Types.api_response, response_error) result
(** Return the same parsed tree used for the successful response. *)

val parse_ollama_response_result :
  ?content_inline_reasoning:Capabilities.content_inline_reasoning -> string ->
  (Types.api_response, response_error) result
(** A synchronous data response is deliverable only after its unique [done]
    field confirms completion. Provider error envelopes may omit this field. *)

val parse_ollama_response : ?content_inline_reasoning:Capabilities.content_inline_reasoning -> string -> (Types.api_response, string) result

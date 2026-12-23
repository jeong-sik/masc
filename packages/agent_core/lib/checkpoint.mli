(** Agent state checkpoint -- versioned JSON serialization.

    Captures conversation state, usage, and the configuration fields represented
    by the checkpoint schema as a pure value for persist/restore. This module
    handles serialization only; file I/O is left to the caller.

    @stability Stable
    @since 0.93.1 *)

(** {1 Version} *)

(** Current checkpoint format version. *)
val checkpoint_version : int

(** {1 Checkpoint type} *)

type t = Checkpoint_types.t =
  { version : int
  ; session_id : string
  ; agent_name : string
  ; model : Types.model
  ; provider_binding : Llm_provider.Types.Reasoning_source.t option
  ; system_prompt : string option
  ; messages : Types.message list
  ; usage : Types.usage_stats
  ; turn_count : int
  ; created_at : float
  ; tools : Types.tool_schema list
  ; tool_choice : Types.tool_choice option
  ; disable_parallel_tool_use : bool
  ; temperature : float option
  ; top_p : float option
  ; top_k : int option
  ; min_p : float option
  ; enable_thinking : bool option
  ; preserve_thinking : bool option
  ; response_format : Types.response_format
  ; reasoning_effort : Llm_provider.Reasoning_effort.t option
  ; cache_system_prompt : bool
  ; context : Context.t
  ; working_context : Yojson.Safe.t option
  ; pending_input : Agent_input_request.pending option
  }

(** {1 Serialization} *)

(** Serialize an exact current checkpoint to JSON. Raises [Invalid_argument]
    when a manually constructed value violates the current contract. *)
val to_json : t -> Yojson.Safe.t

(** Serialize an exact current checkpoint to JSON without raising when a
    manually constructed value violates the current contract. *)
val to_json_result : t -> (Yojson.Safe.t, Error.t) result

(** [drop_unencodable_json cp] is the recovery copy for a checkpoint whose
    encoding is refused: every json payload that cannot be canonically
    encoded is removed (a required payload field becomes an empty object),
    the text around it stays. Returns [None] when the checkpoint already
    encodes or when nothing droppable explains the refusal. The codec still
    rejects the original — see {!to_json_result}. Pending request ownership,
    including its schema, is preserved exactly rather than discarded. *)
val drop_unencodable_json : t -> t option

(** Deserialize only the exact current checkpoint schema. Every other
    version is rejected. The required [provider_binding] field is null only
    when no producing binding has been recorded; no identity is inferred. *)
val of_json : Yojson.Safe.t -> (t, Error.t) result

(** Serialize checkpoint to a JSON string. *)
val to_string : t -> string

(** The provider block codec the execution journal records tool results and
    responses with, base64 media included. A durable owner of provider blocks
    that are not history uses it; checkpoint messages never do. *)
val wire_content_block_to_json_result :
  scope:string -> Llm_provider.Types.content_block -> (Yojson.Safe.t, Error.t) result

val wire_content_block_of_json :
  Yojson.Safe.t -> (Llm_provider.Types.content_block, Error.t) result

(** The JSON one message is written as inside a checkpoint's [messages]: the
    same encoder {!to_json} maps over them, for a caller that needs one
    message's durable bytes (a digest of it, say) without a checkpoint
    around it. Unlike {!to_json_result} it does not validate [json]
    payloads. *)
val message_to_json : Types.message -> Yojson.Safe.t

val message_of_json : Yojson.Safe.t -> (Types.message, Error.t) result
(** Decode one canonical checkpoint message under the current message contract.
    Malformed JSON values return serialization errors. *)

(** Deserialize checkpoint from a JSON string under the same current-only
    contract as {!of_json}. *)
val of_string : string -> (t, Error.t) result

(** {1 Queries} *)

(** {1 Usage stats JSON helpers} *)

(** Serialize processed-response subtotals and explicit missing-payload
    coverage. Numeric zero alone is not complete usage evidence. *)
val usage_to_json : Types.usage_stats -> Yojson.Safe.t

(** Deserialize exact current usage stats, requiring coverage metadata and
    validating [0 <= missing_usage_responses <= api_calls]. Missing metadata
    is rejected, never inferred as complete historical coverage. *)
val usage_of_json : Yojson.Safe.t -> (Types.usage_stats, Error.t) result

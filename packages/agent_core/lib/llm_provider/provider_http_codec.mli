(** Private HTTP wire-codec projection used by Complete sync and stream paths.

    The Dune library marks this module private, so external AGENT_CORE consumers keep
    using [Provider_config] and [Complete] without a codec-selection API. *)

type t = private
  | Anthropic_messages
  | Openai_chat
  | Openai_responses
  | Ollama_chat
  | Gemini_generate_content
  | Glm_chat

val anthropic_messages : t
val openai_chat : t
val openai_responses : t
val ollama_chat : t
val gemini_generate_content : t

(** Single mapping from wire codec to the {!Types.output_token_envelope}
    carried in request bodies and {!Input_budget} calculations. *)
val output_token_envelope : t -> Types.output_token_envelope

type json_schema_wire =
  | Raw_schema
  | Openai_named_schema

(** Project one validated provider config to its serializer/parser contract.

    [Kimi] always selects Anthropic Messages, including through a custom proxy
    path. Kimi's OpenAI-compatible endpoint must be declared as
    [Provider_config.OpenAI_compat]. Model and provider-name strings never
    select the codec. *)
val of_config : Provider_config.t -> t

(** Version-stable identifier for canonical request fingerprints. *)
val fingerprint_tag : t -> string

val is_chat_completions_tag : string -> bool
(** Recognize only the persisted identifiers of the shared Chat serializer. *)

(** Serializer-owned schema shape for this wire codec. *)
val json_schema_wire
  :  ?chat_dialect:Capabilities.json_schema_dialect
  -> t
  -> json_schema_wire

(** Whether this wire codec has a concrete JSON-mode serializer. *)
val supports_json_mode : t -> bool

(** Shared by sync and stream decoders. A missing count and an invalid
    explicit count both project to [None], but only absence permits an
    independently measured timing to supply the value. *)
module Cache_usage : sig
  type cache_creation_breakdown =
    { total_input_tokens : int option
    ; ephemeral_5m_input_tokens : int option
    ; ephemeral_1h_input_tokens : int option
    ; inferred_write_lifetime : Types.cache_write_lifetime option
    ; cache_write_breakdown : Types.cache_write_breakdown option
    }
  val anthropic_creation : Yojson.Safe.t -> cache_creation_breakdown
  val anthropic_read : Yojson.Safe.t -> int option
  val anthropic_input : exclusive:int -> creation:int -> read:int -> int option
  (** Only a complete representable sum is an inclusive denominator. *)
end

(** Timing groups belong to a single provider reading. A usage count on
    its own does not establish a decoder count. *)
module Timing : sig
  val chat : Yojson.Safe.t -> Types.inference_timings option
  val merge_chat :
    previous:Types.inference_timings option ->
    Types.inference_timings option ->
    Types.inference_timings option

  type ollama_cache =
    | No_cache_field
    | Invalid_inclusive
    | Invalid_exclusive
    | Invalid_cache
    | Inclusive of int
    | Exclusive of int

  val ollama_cache : Yojson.Safe.t -> ollama_cache
  (** Keep a malformed cache reading distinct from a payload with no
      counter. Agreement requires the same prompt accounting convention. *)

  val ollama_prompt :
    prompt_eval_count:int option -> cache:ollama_cache -> int option * int option
  (** Inclusive input and newly evaluated tokens, independently. An
      inclusive cache read cannot increase the reported input. An
      exclusive read requires a representable sum. An invalid read leaves
      only the independent count, if its convention is unambiguous. *)

  type ollama_counts =
    { evaluated : int option
    ; decoded : int option
    ; invalid_count : bool
    }

  val ollama_counts : Yojson.Safe.t -> ollama_counts option
  (** [None] if neither counter was supplied. Within a reading each
      unmeasured direction stays [None], including malformed counts. *)

  val ollama_ms : Yojson.Safe.t -> string -> float option
end

(** Presence of unambiguous provider counters, independent of the historical
    zero-filled [api_usage] representation. *)
module Token_usage : sig
  type observation

  val empty : observation

  type anthropic_wire_usage =
    | Usage_unreported
    | Input_rejected
    | Input_reported of
        { exclusive_input_tokens : int
        ; output_tokens : int option
        ; cache : Types.reported_cache_usage
        }

  val anthropic_wire_usage : Yojson.Safe.t -> anthropic_wire_usage
  (** One Messages or CLI envelope. Keep the exclusive count only when
      adding its reported cache components gives a representable total. *)

  (** Observe one decoded response or usage-bearing stream frame. Omitted
      cumulative counters preserve earlier evidence. A rejected update
      withholds the inclusive input until the affected field is repaired.
      A flat total and its lifetime allocation are distinct observations. *)
  val observe : t -> observation -> Yojson.Safe.t -> observation

  (** Incrementally normalize the fields published to a stream consumer
      using the same cumulative reading as final response accounting. *)
  val anthropic_event : observation -> Yojson.Safe.t -> observation * Types.delta_usage

  val chat_delta :
    include_timing:bool -> Yojson.Safe.t -> (Yojson.Safe.t option * Types.delta_usage) option
  (** Counters for one Chat packet and its unique usage object for charges.
      An ambiguous object withdraws counters without selecting a bill. *)

  val responses_delta : Yojson.Safe.t -> Types.delta_usage option
  (** Sparse counters for a single Responses envelope. *)

  val overlay_cache_writes :
    previous:Types.delta_usage -> Types.delta_usage -> Types.delta_usage
  (** Replace only the write counters named by a sparse event. Resolve
      lifetime allocations and rejected fields as for an HTTP response.
      Full snapshots replace the entire allocation. For unmasked events
      a rejection can retain the prior reported count as diagnostic
      evidence. It cannot authorize attribution while rejected. *)

  val chat_metadata_only : Yojson.Safe.t -> bool
  (** A single empty choices array with absent, null or empty usage.
      Duplicate keys do not qualify, even if the first value is empty. *)

  val usage_changed : t -> before:observation -> observation -> bool
  (** An apparently empty packet can withdraw a counter or adjust a
      timing-derived cache reading. *)

  val iter_events :
    t -> observation -> (Types.sse_event -> unit) -> Types.sse_event list -> unit
  (** Deliver the cache observation used in final accounting. Flat start
      counters default to zero for compatibility. Supply a usage-only delta
      after such a start when a missing counter would be mistaken for zero. *)

  val compatibility_usage : Types.delta_usage -> Types.api_usage option
  (** Project a cumulative reading onto integer counters. When a direction
      has been withdrawn, preserve only the independent reported charge. *)

  (** Use the codec's inclusive accounting only for directions with evidence. *)
  val attach : t -> observation -> Types.api_response -> Types.api_response

  (** A native prefill can expose cache activity even without token usage.
      An explicit usage field takes precedence over a timing. *)
  val prefill_cache_hit : observation -> Types.api_response -> bool option

  (** A visit subtotal requires both directions, a consistent cache
      partition and a valid price if reported. *)
  val subtotal : Types.api_response -> Types.api_usage option
end

(** Model evidence from validated stream frames, independent of the public
    message lifecycle. A conflicting name invalidates attribution for the
    rest of this HTTP attempt. *)
module Stream_model : sig
  type observation

  val empty : observation
  val observe_response : observation -> Yojson.Safe.t -> observation
  val attach : t -> observation -> Types.api_response -> Types.api_response
end

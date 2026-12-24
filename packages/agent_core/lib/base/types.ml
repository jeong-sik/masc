(** Base types for Agent Core.

    LLM-level types (role, message, content_block, etc.) are defined in
    {!Llm_provider.Types} and re-exported through the public core surface.
    Agent-specific types (model, agent_config, agent_state) remain local. *)

(* ================================================================ *)
(* Re-export all LLM provider types                                  *)
(* ================================================================ *)
include Llm_provider.Types

(* ================================================================ *)
(* History content                                                  *)
(* ================================================================ *)

type media_source = History.media_source =
  | Stored of History.stored
  | Url of string
  | File_id of string

let pp_media_source = History.pp_media_source
let show_media_source = History.show_media_source

type content_block = media_source content_block_with

let pp_content_block = History.pp_content_block
let show_content_block = History.show_content_block

type message = media_source message_with

let pp_message = History.pp_message
let show_message = History.show_message

module Message_value = struct
  type t = message

  let equal = Message_value_with.equal

  let hash =
    Message_value_with.hash ~source_hint:(function
      | Stored stored ->
        Message_value_with.string_hint (Agent_core_sha256.to_raw_string stored.History.sha256)
      | Url url -> Message_value_with.string_hint url
      | File_id file_id -> Message_value_with.string_hint file_id)
  ;;
end

(* ================================================================ *)
(* tool_choice JSON parsing -- depends on AGENT_CORE Error module           *)
(* ================================================================ *)

let tool_choice_of_json json =
  let open Yojson.Safe.Util in
  try
    match json |> member "type" |> to_string with
    | "auto" -> Ok Auto
    | "any" -> Ok Any
    | "tool" ->
      let name = json |> member "name" |> to_string in
      Ok (Tool name)
    | "none" -> Ok None_
    | other ->
      Error
        (Error.Serialization (UnknownVariant { type_name = "tool_choice"; value = other }))
  with
  | Yojson.Safe.Util.Type_error (msg, _) ->
    Error
      (Error.Serialization
         (JsonParseError { detail = Printf.sprintf "Invalid tool_choice JSON: %s" msg }))
;;

let response_format_of_json json =
  let open Yojson.Safe.Util in
  try
    match json with
    | `Assoc _ ->
      (match json |> member "type" |> to_string with
       | "off" -> Ok Off
       | "json_mode" -> Ok JsonMode
       | "raw_json_schema" ->
         (match json |> member "schema" with
          | `Null ->
            Error
              (Error.Serialization
                 (JsonParseError
                    { detail = "Invalid response_format JSON: missing schema" }))
          | schema -> Ok (JsonSchema (Raw_schema schema)))
       | "named_json_schema" ->
         let envelope = json |> member "schema" in
         (match envelope |> member "schema" with
          | `Null ->
            Error
              (Error.Serialization
                 (JsonParseError
                    { detail = "Invalid named response_format JSON: missing schema" }))
          | schema ->
            let name = envelope |> member "name" |> to_string in
            let strict =
              match envelope |> member "strict" with
              | `Null -> None
              | value -> Some (to_bool value)
            in
            let description =
              match envelope |> member "description" with
              | `Null -> None
              | value -> Some (to_string value)
            in
            Ok (JsonSchema (Named_schema { name; schema; strict; description })))
       | other ->
         Error
           (Error.Serialization
              (UnknownVariant { type_name = "response_format"; value = other })))
    | _ ->
      Error
        (Error.Serialization
           (JsonParseError { detail = "Invalid response_format JSON: expected object" }))
  with
  | Yojson.Safe.Util.Type_error (msg, _) ->
    Error
      (Error.Serialization
         (JsonParseError
            { detail = Printf.sprintf "Invalid response_format JSON: %s" msg }))
;;

(* ================================================================ *)
(* Agent-specific types (internal to AGENT_CORE)                             *)
(* ================================================================ *)

(** Exact provider model identifier.

    AGENT_CORE does not expand aliases or choose a model on the caller's behalf.
    Provider/model catalogs may expose their own explicit defaults at their
    typed resolution boundary. *)
type model = string [@@deriving yojson, show]

(** Project an exact model identifier to its wire representation. *)
let model_to_string model = model

(** Agent configuration *)
type agent_config =
  { name : string
  ; model : model
  ; system_prompt : string option
  ; max_tokens : int option
    (** [None] = resolve from model capabilities at request time *)
  ; temperature : float option
  ; top_p : float option
  ; top_k : int option
  ; min_p : float option
  ; enable_thinking : bool option
  ; preserve_thinking : bool option
  ; response_format : response_format
  ; reasoning_effort : Llm_provider.Reasoning_effort.t option
  ; tool_choice : tool_choice option
  ; disable_parallel_tool_use : bool
    (* Anthropic: tool_choice.disable_parallel_tool_use, Openai: parallel_tool_calls=false *)
  ; cache_system_prompt : bool
    (* Anthropic prompt caching opt-in: cache_control on the system prompt,
       the last tool, and a top-level automatic breakpoint that advances
       with the conversation so message history is read from cache. *)
  ; cache_extended_ttl : bool (* true=1h TTL (2x write cost), false=5min default *)
  ; cache_session_key : string option
  ; initial_messages : message list
    (* Seed conversation with prior history on first run *)
  ; yield_on_tool : bool
    (** Release LLM slot during tool execution, re-acquire before next turn. @since 0.100.0 *)
  ; max_tool_rounds : int option
    (** Ceiling on how many times one run may continue after executing tools.
        [None] leaves the loop unbounded, which is what it was: the loop
        recursed on every tool round and stopped only when the model finished,
        errored, or ran a terminal tool, so a turn ended by exhausting wall
        clock or context rather than by any declared bound. Reaching the
        ceiling is reported as [`Tool_round_limit_exceeded] rather than a
        quiet stop, because a truncated run that looks like a completed one is
        worse than a failed one. *)
  }
[@@deriving show]

let default_config ~model =
  { name = "agent"
  ; model
  ; system_prompt = None
  ; max_tokens = None
  ; temperature = None
  ; top_p = None
  ; top_k = None
  ; min_p = None
  ; enable_thinking = None
  ; preserve_thinking = None
  ; response_format = Off
  ; reasoning_effort = None
  ; tool_choice = None
  ; disable_parallel_tool_use = false
  ; cache_system_prompt = false
  ; cache_extended_ttl = false
  ; cache_session_key = None
  ; initial_messages = []
  ; yield_on_tool = false
  ; max_tool_rounds = None
  }
;;

type pricing_gap =
  | Usage_not_reported
  | Model_identity_unavailable
  | Pricing_unavailable of string
[@@deriving show]

(** Processed-response subtotals. Payload presence is distinct from per-field
    provenance; see the public contract for the remaining integer-API limit. *)
type usage_stats =
  { total_input_tokens : int
  ; total_output_tokens : int
  ; total_cache_creation_input_tokens : int
  ; total_cache_read_input_tokens : int
  ; api_calls : int
  ; missing_usage_responses : int
  ; estimated_cost_usd : float
  ; pricing_gap : pricing_gap option
  }
[@@deriving show]

let empty_usage =
  { total_input_tokens = 0
  ; total_output_tokens = 0
  ; total_cache_creation_input_tokens = 0
  ; total_cache_read_input_tokens = 0
  ; api_calls = 0
  ; missing_usage_responses = 0
  ; estimated_cost_usd = 0.0
  ; pricing_gap = None
  }
;;

let sat_add_non_negative a b =
  let a = if a < 0 then 0 else a in
  let b = if b < 0 then 0 else b in
  if a > Int.max_int - b then Int.max_int else a + b
;;

let add_usage stats (u : api_usage) =
  { total_input_tokens = sat_add_non_negative stats.total_input_tokens u.input_tokens
  ; total_output_tokens = sat_add_non_negative stats.total_output_tokens u.output_tokens
  ; total_cache_creation_input_tokens =
      sat_add_non_negative
        stats.total_cache_creation_input_tokens
        u.cache_creation_input_tokens
  ; total_cache_read_input_tokens =
      sat_add_non_negative
        stats.total_cache_read_input_tokens
        u.cache_read_input_tokens
  ; api_calls = stats.api_calls + 1
  ; missing_usage_responses = stats.missing_usage_responses
  ; estimated_cost_usd = stats.estimated_cost_usd
  ; pricing_gap = stats.pricing_gap
  }
;;

let add_missing_usage stats =
  { stats with
    api_calls = stats.api_calls + 1
  ; missing_usage_responses = stats.missing_usage_responses + 1
  ; pricing_gap =
      (match stats.pricing_gap with
       | None -> Some Usage_not_reported
       | Some _ as gap -> gap)
  }
;;

(** Agent state *)
type agent_state =
  { config : agent_config
  ; provider_binding : Reasoning_source.t option
  ; messages : message list
  ; turn_count : int
  ; usage : usage_stats
  }
[@@deriving show]

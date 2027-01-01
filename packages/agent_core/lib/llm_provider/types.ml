(** Unified LLM provider types.

    Single source of truth for message, response, tool, and streaming types.
    Downstream consumers link against this module directly.

    @since 0.42.0 *)

(** {1 Message Types} *)

(** Role in a conversation.
    4-variant superset: System and Tool are required by multi-agent
    coordinators that inject system prompts and relay tool results. *)
type role =
  | System
  | User
  | Assistant
  | Tool
[@@deriving yojson, show]

let role_to_string = function
  | System -> "system"
  | User -> "user"
  | Assistant -> "assistant"
  | Tool -> "tool"
;;

let role_of_string = function
  | "system" -> Some System
  | "user" -> Some User
  | "assistant" -> Some Assistant
  | "tool" -> Some Tool
  | _ -> None
;;

(** {1 Tool Types} *)

(* One schema authority, including its private constructor/decoder boundary.
   This public module adds message/response contracts without duplicating any
   schema types or converter implementations. *)
include Tool_schema_contract

(** Tool execution outcome types. *)

type tool_error_class =
  | Transient
  | Deterministic
  | Unknown
[@@deriving yojson, show]

type tool_failure_kind =
  | Validation_error
  | Recoverable_tool_error
  | Non_retryable_tool_error
  | Reported_tool_error
  | Unattributed_tool_error
  | Writer_exited_tool_error
[@@deriving yojson, show]

type tool_failure_provenance =
  { failure_kind : tool_failure_kind
  ; error_class : tool_error_class option
  }
[@@deriving show]

type tool_result_outcome =
  | Tool_succeeded
  | Tool_failed of tool_failure_provenance
[@@deriving show]

let tool_failure_kind_is_recoverable = function
  | Validation_error | Recoverable_tool_error -> true
  | Non_retryable_tool_error
  | Reported_tool_error
  | Unattributed_tool_error
  | Writer_exited_tool_error -> false
;;

let tool_result_outcome_is_error = function
  | Tool_succeeded -> false
  | Tool_failed _ -> true
;;

type tool_error =
  { message : string
  ; recoverable : bool
  ; error_class : tool_error_class option
  }


(** Tool choice mode *)
type tool_choice =
  | Auto
  | Any
  | Tool of string
  | None_ (** Disables tool use. Anthropic: {type:none}, Openai: "none" *)
[@@deriving show]

let tool_choice_to_json = function
  | Auto -> `Assoc [ "type", `String "auto" ]
  | Any -> `Assoc [ "type", `String "any" ]
  | Tool name -> `Assoc [ "type", `String "tool"; "name", `String name ]
  | None_ -> `Assoc [ "type", `String "none" ]
;;

type json_schema =
  | Raw_schema of Yojson.Safe.t
  | Named_schema of
      { name : string
      ; schema : Yojson.Safe.t
      ; strict : bool option
      ; description : string option
      }
[@@deriving show]

let json_schema_domain = function
  | Raw_schema schema | Named_schema { schema; _ } -> schema
;;

let json_schema_to_json = function
  | Raw_schema schema -> schema
  | Named_schema { name; schema; strict; description } ->
    `Assoc
      ([ "name", `String name; "schema", schema ]
       @ (match strict with None -> [] | Some value -> [ "strict", `Bool value ])
       @ (match description with
          | None -> []
          | Some value -> [ "description", `String value ]))
;;

type response_format =
  | Off
  | JsonMode
  | JsonSchema of json_schema
[@@deriving show]

let response_format_to_json = function
  | Off -> `Assoc [ "type", `String "off" ]
  | JsonMode -> `Assoc [ "type", `String "json_mode" ]
  | JsonSchema (Raw_schema schema) ->
    `Assoc [ "type", `String "raw_json_schema"; "schema", schema ]
  | JsonSchema (Named_schema _ as schema) ->
    `Assoc [ "type", `String "named_json_schema"; "schema", json_schema_to_json schema ]
;;

(** {1 Content Types} *)

(** A media block's source: the carrier and its payload together. *)
type media_source =
  | Base64 of string (** Base64-encoded bytes. *)
  | Url of string
  | File_id of string
[@@deriving show]

(** A carrier without its payload, for records that keep the carrier after the
    payload has gone elsewhere. *)
type media_source_kind =
  | Base64_kind
  | Url_kind
  | File_id_kind
[@@deriving show]

let media_source_kind_to_string = function
  | Base64_kind -> "base64"
  | Url_kind -> "url"
  | File_id_kind -> "file_id"
;;

let media_source_kind_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "base64" -> Some Base64_kind
  | "url" -> Some Url_kind
  | "file_id" -> Some File_id_kind
  | _ -> None
;;

let media_source_kind_of_source = function
  | Base64 _ -> Base64_kind
  | Url _ -> Url_kind
  | File_id _ -> File_id_kind
;;

let media_source_wire_tag source =
  media_source_kind_to_string (media_source_kind_of_source source)
;;

let media_source_of_wire_tag raw : (string -> media_source) option =
  match media_source_kind_of_string raw with
  | Some Base64_kind -> Some (fun payload -> Base64 payload)
  | Some Url_kind -> Some (fun payload -> Url payload)
  | Some File_id_kind -> Some (fun payload -> File_id payload)
  | None -> None
;;

let media_source_payload = function
  | Base64 payload | Url payload | File_id payload -> payload
;;

(* [first] fixes the carrier; [rest_rev] holds the later payloads, newest
   first, so adding one is a cons and the join happens once. *)
type media_chunks =
  { first : media_source
  ; rest_rev : string list
  }

let media_chunks_start first = { first; rest_rev = [] }

let media_chunks_add chunks chunk =
  match chunks.first, chunk with
  | Base64 _, Base64 payload | Url _, Url payload | File_id _, File_id payload ->
    (* Empty deltas add no bytes, so a byte cap cannot bound their count.
       Retain the first carrier without keeping a list node for each one. *)
    if String.length payload = 0
    then Some chunks
    else Some { chunks with rest_rev = payload :: chunks.rest_rev }
  | Base64 _, (Url _ | File_id _)
  | Url _, (Base64 _ | File_id _)
  | File_id _, (Base64 _ | Url _) -> None
;;

let media_chunks_kind chunks = media_source_kind_of_source chunks.first

let media_chunks_source { first; rest_rev } =
  match rest_rev with
  | [] -> first
  | _ :: _ ->
    let join head = String.concat "" (head :: List.rev rest_rev) in
    (match first with
     | Base64 head -> Base64 (join head)
     | Url head -> Url (join head)
     | File_id head -> File_id (join head))
;;

type reasoning_detail =
  { raw : Yojson.Safe.t
  ; text : string option
  }
[@@deriving show]

(** A content block over a media source. The provider instantiates it with
    {!media_source}, which carries payloads; history instantiates it with a
    source that holds bytes by reference. Constructors are shared, so code
    that reads only kinds, positions, text or reasoning is written once for
    both. *)
type 'source content_block_with =
  | Text of string
  | Thinking of
      { content : string
      ; signature : string option
        (** [Some s]: Anthropic cryptographic signature, replayed byte-exact on
            tool turns (never sanitized or re-encoded). Only the Anthropic wire
            parse populates it; every other backend constructs [None].

            [None] says this block carries no signature, not that the provider
            has none. Gemini signs too, and its [thoughtSignature] rides in a
            {!RedactedThinking} carrier instead — see
            [Backend_gemini.gemini_thought_signature_carrier] — which is why
            {!Reasoning_dialect} gives Gemini a replay policy that keeps signed
            parts attached to their exact response part. Reading [None] here as
            "Gemini is signature-less" contradicts that policy and is the
            misreading this paragraph exists to prevent.

            Replaces the former [thinking_type : string], which conflated this
            signature with a free-form provider label ("reasoning" /
            "thinking" / "reasoning_summary") that no consumer read. *)
      }
  | ReasoningDetails of
      { reasoning_content : string option
      ; details : reasoning_detail list
      }
  | RedactedThinking of string
  | ToolUse of
      { id : string
      ; name : string
      ; input : Yojson.Safe.t
      }
  | ToolResult of
      { tool_use_id : string
      ; content : string
      ; outcome : tool_result_outcome
      ; json : Yojson.Safe.t option
        (** Parsed JSON payload when available. Consumers
                        should prefer [json] over [content] for structured access.
                        [content] remains the canonical string for API serialization. *)
      ; content_blocks : 'source content_block_with list option
        (** Structured multi-block result (e.g. text + image). When [Some],
                        providers that accept an array tool_result content serialize
                        the blocks; [content] stays the canonical string fallback. *)
      }
  | ToolReference of { tool_name : string }
  | Image of
      { media_type : string
      ; source : 'source
      }
  | Document of
      { media_type : string
      ; source : 'source
      }
  | Audio of
      { media_type : string
      ; source : 'source
      }
[@@deriving show]

type content_block = media_source content_block_with [@@deriving show]

type tool_output =
  { content : string
  ; content_blocks : content_block list option
    (** Model-visible structured content. [None] denotes text-only output. *)
  ; _meta : Yojson.Safe.t option
    (** Optional structured metadata forwarded to the MCP [tool_result._meta]
        field. [None] omits the field on the wire. *)
  }

type tool_result = (tool_output, tool_error) result

let tool_result_of_outcome ?content_blocks ~content = function
  | Tool_succeeded -> Ok { content; content_blocks; _meta = None }
  | Tool_failed { failure_kind; error_class } ->
    Error
      { message = content
      ; recoverable = tool_failure_kind_is_recoverable failure_kind
      ; error_class
      }
;;


let reasoning_details_text
      ~(reasoning_content : string option)
      ~(details : reasoning_detail list)
  : string
  =
  let details_text =
    details
    |> List.filter_map (fun (detail : reasoning_detail) -> detail.text)
    |> String.concat ""
  in
  match reasoning_content with
  | Some content -> if content = "" then details_text else content
  | None -> details_text
;;

(** Message metadata: extensible typed key-value pairs attached to a message.
    Keys are caller-defined strings; values are JSON payloads. *)
type metadata = (string * Yojson.Safe.t) list [@@deriving show]

(* Host-owned attribution of a User input: who said it, as the host that
   created the message knows it. AGENT_CORE owns only the key. The payload is
   the host's typed value encoded as JSON; AGENT_CORE never reads it, never
   sends it to a provider, and does not let it change request shape (see
   [Conversation_metadata.is_mergeable_followup]). *)
module Input_speaker = struct
  type classification =
    | Absent
    | Present of Yojson.Safe.t
    | Duplicate

  let key = "agent_core.input_speaker.v1"
  let entry payload = key, payload

  let classify metadata =
    match
      List.filter_map
        (fun (field_key, value) ->
           if String.equal field_key key then Some value else None)
        metadata
    with
    | [] -> Absent
    | [ payload ] -> Present payload
    | _ :: _ :: _ -> Duplicate
  ;;

  let without metadata =
    List.filter (fun (field_key, _) -> not (String.equal field_key key)) metadata
  ;;
end

module Conversation_metadata = struct
  type run_boundary =
    | Absent
    | Present
    | Invalid
    | Duplicate

  let run_boundary_key = "agent_core.agent_run_boundary.v1"
  let run_boundary_entry = run_boundary_key, `Bool true
  let run_boundary = [ run_boundary_entry ]

  let classify_run_boundary metadata =
    let values =
      List.filter_map
        (fun (key, value) ->
           if String.equal key run_boundary_key then Some value else None)
        metadata
    in
    match values with
    | [] -> Absent
    | [ `Bool true ] -> Present
    | [ _ ] -> Invalid
    | _ -> Duplicate
  ;;

  (* The input speaker is attribution the provider never sees, so it alone
     must not keep a follow-up out of the tool-result span. *)
  let is_mergeable_followup metadata =
    match Input_speaker.classify metadata with
    | Input_speaker.Duplicate -> false
    | Input_speaker.Absent | Input_speaker.Present _ ->
      (match Input_speaker.without metadata with
       | [] -> true
       | rest -> classify_run_boundary rest = Present && List.length rest = 1)
  ;;
end

(* The time a Tool message's results entered the conversation. Only the live
   turn knows it; the journal replay leaves the key out rather than stamp the
   replay time (RFC replayed-tool-results-carry-their-time, D1). *)
module Tool_results_appended_at = struct
  type classification =
    | Absent
    | Present of float
    | Invalid
    | Duplicate

  let key = "agent_core.tool_results_appended_at.v1"
  let entry ~appended_at = key, `Float appended_at

  let classify metadata =
    match
      List.filter_map
        (fun (field_key, value) ->
           if String.equal field_key key then Some value else None)
        metadata
    with
    | [] -> Absent
    | [ `Float appended_at ] when Float.is_finite appended_at -> Present appended_at
    | [ _ ] -> Invalid
    | _ :: _ :: _ -> Duplicate
  ;;

  let without metadata =
    List.filter (fun (field_key, _) -> not (String.equal field_key key)) metadata
  ;;
end

let pp_digest fmt digest = Format.fprintf fmt "%S" (Agent_core_sha256.to_hex digest)

(** Exact producer binding for stored reasoning artifacts. *)
module Reasoning_source = struct
  type provider_instance = Provider_instance_id of (Agent_core_sha256.t [@printer pp_digest])
  [@@deriving show]

  type t =
    { provider_kind : Provider_kind.t
    ; provider_instance : provider_instance
    ; canonical_model_id : string
    ; replay_contract : Reasoning_replay_contract.t
    }
  [@@deriving show]

  type classification =
    | Absent
    | Present of t
    | Invalid
    | Duplicate
  [@@deriving show]

  let key = "agent_core.reasoning_source.v2"

  let provider_instance ~base_url ~request_path =
    let canonical value = Uri.of_string value |> Uri.canonicalize |> Uri.to_string in
    let material = canonical base_url ^ "\000" ^ canonical request_path in
    Provider_instance_id (Agent_core_sha256.digest_string material)
  ;;

  let create ~provider_kind ~provider_instance ~canonical_model_id ~replay_contract =
    if String.trim canonical_model_id = ""
    then Error "canonical_model_id must not be blank"
    else Ok { provider_kind; provider_instance; canonical_model_id; replay_contract }
  ;;

  let equal left right =
    left.provider_kind = right.provider_kind
    && left.provider_instance = right.provider_instance
    && String.equal left.canonical_model_id right.canonical_model_id
    && Reasoning_replay_contract.equal left.replay_contract right.replay_contract
  ;;

  (* Everything except the concrete endpoint: same provider kind, same
     canonical request model, same typed replay contract. This is the widest
     difference a self-contained reasoning text can survive, because none of
     those three dimensions changed — only the base URL / request path the
     bytes travelled over. *)
  let same_contract_and_model stored target =
    stored.provider_kind = target.provider_kind
    && String.equal stored.canonical_model_id target.canonical_model_id
    && Reasoning_replay_contract.equal stored.replay_contract target.replay_contract
  ;;

  let rotation_admits
        ~(rotation_policy : Reasoning_replay_contract.rotation_policy)
        ~stored
        ~target
    =
    match rotation_policy with
    | Require_identical_source -> equal stored target
    | Allow_endpoint_rotation -> same_contract_and_model stored target
  ;;

  let to_json source =
    let (Provider_instance_id provider_instance_id) = source.provider_instance in
    `Assoc
      [ "provider_kind", `String (Provider_kind.to_string source.provider_kind)
      ; "provider_instance_id", `String (Agent_core_sha256.to_hex provider_instance_id)
      ; "canonical_model_id", `String source.canonical_model_id
      ; "replay_contract", Reasoning_replay_contract.to_yojson source.replay_contract
      ]
  ;;

  let values_for key fields =
    List.filter_map
      (fun (field_key, value) -> if String.equal field_key key then Some value else None)
      fields
  ;;

  let of_json json =
    (* Inspect the original value. Tool payload normalization supplies only
       the duplicate-key witness here; identity bytes are never repaired. *)
    let _, duplicates = Json_object_keys.deduplicate json in
    match
      ( duplicates
      , Json_decode_fields.object_fields
          ~context:"reasoning source"
          ~required:
            [ "provider_kind"; "provider_instance_id"; "canonical_model_id"; "replay_contract" ]
          json )
    with
    | [], Ok fields ->
      (match
         ( List.assoc "provider_kind" fields
         , List.assoc "provider_instance_id" fields
         , List.assoc "canonical_model_id" fields )
       with
       | `String provider_raw, `String provider_instance_id, `String canonical_model_id ->
         (match
            Provider_kind.of_string provider_raw, Agent_core_sha256.of_hex provider_instance_id
          with
          | Some provider_kind, Ok provider_instance_id
            when String.equal provider_raw (Provider_kind.to_string provider_kind) ->
            (match Reasoning_replay_contract.of_yojson (List.assoc "replay_contract" fields) with
             | Error _ -> None
             | Ok replay_contract ->
               (match
                  create
                    ~provider_kind
                    ~provider_instance:(Provider_instance_id provider_instance_id)
                    ~canonical_model_id
                    ~replay_contract
                with
                | Ok source -> Some source
                | Error _ -> None))
          | (Some _ | None), (Ok _ | Error _) -> None)
       | _ -> None)
    | _ :: _, _ | [], Error _ -> None
  ;;

  let entry source = key, to_json source
  let metadata source = [ entry source ]
  let to_yojson = to_json

  let of_yojson json =
    match of_json json with
    | Some source -> Ok source
    | None -> Error "Reasoning_source: invalid JSON"
  ;;

  let classify metadata =
    let values = values_for key metadata in
    match values with
    | [] -> Absent
    | [ value ] ->
      (match of_json value with
       | Some source -> Present source
       | None -> Invalid)
    | _ -> Duplicate
  ;;

  let add source metadata =
    match classify metadata with
    | Absent -> Ok (entry source :: metadata)
    | Present existing when equal existing source -> Ok metadata
    | Present _ -> Error "conflicting reasoning source"
    | Invalid -> Error "malformed reasoning source"
    | Duplicate -> Error "duplicate reasoning source"
  ;;
end

(** Creation-prefix identity for a stored reasoning artifact. See the mli. *)
module Reasoning_prefix = struct
  type t =
    { request_digest : Agent_core_sha256.t [@printer pp_digest]
    ; message_digest : Agent_core_sha256.t [@printer pp_digest]
    }
  [@@deriving show]

  type classification =
    | Absent
    | Present of t
    | Invalid
    | Duplicate
  [@@deriving show]

  let key = "agent_core.reasoning_prefix.v2"

  let to_json (prefix : t) =
    `Assoc
      [ "request_digest", `String (Agent_core_sha256.to_hex prefix.request_digest)
      ; "message_digest", `String (Agent_core_sha256.to_hex prefix.message_digest)
      ]
  ;;

  let of_json json =
    match
      Json_decode_fields.object_fields
        ~context:"reasoning prefix"
        ~required:[ "request_digest"; "message_digest" ]
        json
    with
    | Error _ -> None
    | Ok fields ->
      (match List.assoc "request_digest" fields, List.assoc "message_digest" fields with
       | `String request_digest, `String message_digest ->
         (match
            Agent_core_sha256.of_hex request_digest, Agent_core_sha256.of_hex message_digest
          with
          | Ok request_digest, Ok message_digest -> Some { request_digest; message_digest }
          | Error _, _ | _, Error _ -> None)
       | _ -> None)
  ;;

  let entry prefix = key, to_json prefix
  let metadata prefix = [ entry prefix ]
  let to_yojson = to_json

  let of_yojson json =
    match of_json json with
    | Some prefix -> Ok prefix
    | None -> Error "Reasoning_prefix: invalid JSON"
  ;;

  let classify metadata =
    let values = Reasoning_source.values_for key metadata in
    match values with
    | [] -> Absent
    | [ value ] ->
      (match of_json value with
       | Some prefix -> Present prefix
       | None -> Invalid)
    | _ -> Duplicate
  ;;
end

(** A single message in the conversation.
    [name] identifies the speaker (e.g. tool result source).
    [tool_call_id] links a tool result back to its tool_use request. *)
type message_origin =
  | Conversation
  | System_context
  | Historical_system_context
  | Recovery_instruction
  | Tool_result_followup
  | Agent_instruction
  | Outside_context
[@@deriving show]

let message_origin_to_string = function
  | Conversation -> "conversation"
  | System_context -> "system_context"
  | Historical_system_context -> "historical_system_context"
  | Recovery_instruction -> "recovery_instruction"
  | Tool_result_followup -> "tool_result_followup"
  | Agent_instruction -> "agent_instruction"
  | Outside_context -> "outside_context"

let message_origin_of_string = function
  | "conversation" -> Some Conversation
  | "system_context" -> Some System_context
  | "historical_system_context" -> Some Historical_system_context
  | "recovery_instruction" -> Some Recovery_instruction
  | "tool_result_followup" -> Some Tool_result_followup
  | "agent_instruction" -> Some Agent_instruction
  | "outside_context" -> Some Outside_context
  | _ -> None

(** A message over a media source; see {!content_block_with}. *)
type 'source message_with =
  { role : role
  ; origin : message_origin
  ; content : 'source content_block_with list
  ; name : string option [@default None]
  ; tool_call_id : string option [@default None]
  ; metadata : metadata [@default []]
  }
[@@deriving show]

type message = media_source message_with [@@deriving show]

module Message_value_with = struct
  let equal (left : _ message_with) right = Stdlib.compare left right = 0
  let mix accumulator value = ((accumulator * 65599) lxor value) land max_int

  (* The stride bounds work on large tool results. A stride alone misses
     short identifiers near either end of a long repeated template. Those
     messages evict each other from the checkpoint memo, which keeps one
     physical identity per hash. Read both ends in whole words. *)
  let string_hint_samples = 32

  let rec sample value step stop hash i =
    if i >= stop then hash
    else sample value step stop (mix hash (Char.code value.[i])) (i + step)
  ;;

  let word_bytes = if Sys.word_size = 64 then 8 else 2

  let[@inline always] word value i =
    if Sys.word_size = 64 then (
      let bits = String.get_int64_le value i in
      (* Equal changes in the two halves would cancel under a plain XOR. *)
      mix (Int64.to_int bits) (Int64.to_int (Int64.shift_right_logical bits 32)))
    else String.get_uint16_le value i
  ;;

  let rec sample_ends value tail hash i =
    if i >= string_hint_samples then hash
    else
      let hash = mix hash (word value i) in
      let hash = mix hash (word value (tail + i)) in
      sample_ends value tail hash (i + word_bytes)
  ;;

  let string_hint value =
    let length = String.length value in
    let step = length / string_hint_samples in
    if length = 0 then 0
    else if step < 2 then mix (sample value 1 length length 0) (Char.code value.[length - 1])
    else
      let tail = length - string_hint_samples in
      let hash = sample_ends value tail length 0 in
      (* Keep the original stride positions between the two ends. *)
      let start =
        if step >= string_hint_samples then step
        else ((string_hint_samples + step - 1) / step) * step
      in
      let hash = sample value step tail hash start in
      (* Mix the folded words down into the low table index bits. *)
      let hash = hash lxor (hash lsr 16) in
      hash lxor (hash lsr 8)
  ;;

  let optional_string_hint = function
    | None -> 0
    | Some value -> string_hint value
  ;;

  let role_hint : role -> int = function
    | System -> 1
    | User -> 2
    | Assistant -> 3
    | Tool -> 4
  ;;

  (* The content blocks carry the distinguishing bytes. [name] and
     [tool_call_id] are [None] on every message of a live 13,871-message
     checkpoint (2026-09-15), so without the blocks the hash takes one value per
     role and a lookup walks that role's whole history. *)
  let block_hint ~source_hint : _ content_block_with -> int = function
    | Text text -> mix 1 (string_hint text)
    | Thinking { content; signature } ->
      mix (mix 2 (string_hint content)) (optional_string_hint signature)
    | ReasoningDetails { reasoning_content; details } ->
      mix (mix 3 (optional_string_hint reasoning_content)) (List.length details)
    | RedactedThinking data -> mix 4 (string_hint data)
    | ToolUse { id; name; _ } -> mix (mix 5 (string_hint id)) (string_hint name)
    | ToolResult { tool_use_id; content; _ } ->
      mix (mix 6 (string_hint tool_use_id)) (string_hint content)
    | ToolReference { tool_name } -> mix 10 (string_hint tool_name)
    | Image { source; _ } -> mix 7 (source_hint source)
    | Document { source; _ } -> mix 8 (source_hint source)
    | Audio { source; _ } -> mix 9 (source_hint source)
  ;;

  let hash ~source_hint (message : _ message_with) =
    let content_hash =
      List.fold_left
        (fun accumulator block -> mix accumulator (block_hint ~source_hint block))
        (mix
           (mix (mix (role_hint message.role) (Hashtbl.hash message.origin))
              (optional_string_hint message.name))
           (optional_string_hint message.tool_call_id))
        message.content
    in
    (* Repeated content can differ only by its occurrence metadata. Read
       one string, never the whole list or an arbitrary JSON subtree. *)
    match message.metadata with
    | (_, `String stamp) :: _ -> mix content_hash (string_hint stamp)
    | _ -> content_hash
  ;;
end

module Message_value = struct
  type t = message

  let equal = Message_value_with.equal

  let hash =
    Message_value_with.hash ~source_hint:(fun source ->
      Message_value_with.string_hint (media_source_payload source))
  ;;
end

(** {1 Response Types} *)

(** Stop reason from API.
    2025-2026 extended: Refusal, ContentFilter, RepetitionTruncation,
    PauseTurn, Compaction, ContextWindowExceeded. *)
type stop_reason =
  | EndTurn
  | StopToolUse
  | MaxTokens
  | StopSequence
  | Refusal (** Policy refusal (Anthropic, OpenAI, Gemini SAFETY). *)
  | ContentFilter (** Provider content-policy filter terminated generation. *)
  | RepetitionTruncation (** Provider repetition guard terminated generation. *)
  | PauseTurn (** Anthropic long-running turn pause. *)
  | Compaction (** Anthropic context compaction. *)
  | ContextWindowExceeded (** Anthropic context window exceeded. *)
  | UnmatchedToolCalls
  (** Internal fail-closed response shape: a provider claimed a tool turn
          but no executable tool block was assembled. This is not a provider
          terminal reason and is constructed only after wire reconciliation. *)
  | Unknown of string
[@@deriving show]

let stop_reason_of_string = function
  | "end_turn" -> EndTurn
  | "tool_use" -> StopToolUse
  | "max_tokens" | "length" | "length_limit" -> MaxTokens
  | "stop_sequence" -> StopSequence
  | "refusal" -> Refusal
  | "content_filter" -> ContentFilter
  | "repetition_truncation" -> RepetitionTruncation
  | "pause_turn" -> PauseTurn
  | "compaction" -> Compaction
  | "model_context_window_exceeded"
  | "context_window_exceeded"
  | "context_length_exceeded"
  | "max_context_length"
  | "context_limit_exceeded" -> ContextWindowExceeded
  | "unmatched_tool_calls" -> UnmatchedToolCalls
  | other -> Unknown other
;;

(* Canonical wire serialization of [stop_reason]: the exact inverse of
   [stop_reason_of_string]. [stop_reason_of_string (stop_reason_to_string r) = r]
   holds for every constructor (with the inherent caveat that [Unknown s]
   collapses to its decoded constructor when [s] is itself a known wire token).
   SSOT for stop-reason wire strings — callers must delegate here instead of
   re-spelling the literals, which previously drifted across modules
   (e.g. "tool_use" vs "stop_tool_use"). *)
let stop_reason_to_string = function
  | EndTurn -> "end_turn"
  | StopToolUse -> "tool_use"
  | MaxTokens -> "max_tokens"
  | StopSequence -> "stop_sequence"
  | Refusal -> "refusal"
  | ContentFilter -> "content_filter"
  | RepetitionTruncation -> "repetition_truncation"
  | PauseTurn -> "pause_turn"
  | Compaction -> "compaction"
  | ContextWindowExceeded -> "model_context_window_exceeded"
  | UnmatchedToolCalls -> "unmatched_tool_calls"
  | Unknown s -> s
;;

(* Stable, low-cardinality telemetry label for [stop_reason]. Identical to
   [stop_reason_to_string] except [Unknown _] collapses to the constant
   ["unknown"] so provider-supplied raw strings cannot explode metric-label
   cardinality. Use for Otel/metric labels; use [stop_reason_to_string] for
   wire/round-trip serialization. The explicit constructor list (rather than a
   wildcard) forces a compile error if a new [stop_reason] variant is added. *)
let stop_reason_to_metric_label = function
  | Unknown _ -> "unknown"
  | ( EndTurn
    | StopToolUse
    | MaxTokens
    | StopSequence
    | Refusal
    | ContentFilter
    | RepetitionTruncation
    | PauseTurn
    | Compaction
    | ContextWindowExceeded
    | UnmatchedToolCalls ) as r -> stop_reason_to_string r
;;

type cache_write_lifetime =
  | Provider_default
  | One_hour
[@@deriving show, yojson]

let cache_write_lifetime_to_string (lifetime : cache_write_lifetime) =
  match lifetime with
  | Provider_default -> "provider_default"
  | One_hour -> "one_hour"
;;

let cache_write_lifetime_of_string : string -> cache_write_lifetime option = function
  | "provider_default" -> Some Provider_default
  | "one_hour" -> Some One_hour
  | _ -> None
;;

type cache_default_ttl =
  | Ttl_undeclared
  | Ttl_seconds of float
[@@deriving show, yojson]

type cache_write_field = Write_total | Default_bucket | One_hour_bucket | Twelve_hour_bucket
[@@deriving show, yojson]

type cache_write_updates = cache_write_field list
[@@deriving show, yojson]

type cache_write_breakdown =
  { provider_default_input_tokens : int
  ; one_hour_input_tokens : int
  ; twelve_hour_input_tokens : int
  ; rejected_fields : cache_write_field list [@default []]
  }
[@@deriving show, yojson]

(* A measured write may span several lifetimes. Do not pick the longest
   bucket or fill a rejected allocation from the request configuration. *)
let single_cache_write_lifetime ~total ~requested ~default_bucket breakdown : cache_write_lifetime option =
  match breakdown with
  | None -> requested
  | Some { provider_default_input_tokens; one_hour_input_tokens; twelve_hour_input_tokens
         ; rejected_fields } ->
    (match total, provider_default_input_tokens, one_hour_input_tokens,
           twelve_hour_input_tokens, rejected_fields with
     | Some 0, 0, 0, 0, [] -> requested
     | Some n, short, 0, 0, [] when n > 0 && short = n -> default_bucket
     | Some n, 0, hour, 0, [] when n > 0 && hour = n -> Some One_hour
     | _ -> None)
;;

type reported_gateway_spend =
  { billing_source : string option
  ; list_cost_usd : float option
  ; allowance_usd : float option
  }
[@@deriving show, yojson]

(** API usage from a single response *)
(* delta_usage is declared before api_usage and inference_telemetry on purpose:
   the records share field labels, and OCaml resolves an unqualified label to
   the most recently defined record — the codebase's pervasive unannotated
   [u.input_tokens] accesses keep meaning api_usage, and [t.reasoning_tokens]
   keeps meaning inference_telemetry. State a delta_usage literal's type (an
   annotation, or a context that already expects delta_usage). *)
type delta_usage =
  { input_tokens : int option
  ; output_tokens : int option
  ; cache_creation_input_tokens : int option
  ; cache_read_input_tokens : int option
  ; input_snapshot : bool [@default false]
  ; output_snapshot : bool [@default false]
  ; cache_read_snapshot : bool [@default false]
  ; cache_write_updates : cache_write_updates [@default []]
  ; cache_snapshot : bool [@default false]
    (** Replace the entire cache observation, including explicit withdrawals.
        Older events update only the fields they carry. *)
  ; cost_usd : float option [@default None]
    (** Optional provider-reported cumulative charge; zero is authoritative. *)
  ; reasoning_tokens : int option [@default None]
    (** Optional provider-reported reasoning/thinking output tokens. *)
  ; cache_write_lifetime : cache_write_lifetime option [@default None]
    (** Optional provider-reported cache write TTL inferred from wire fields. *)
  ; cache_write_breakdown : cache_write_breakdown option [@default None]
  ; gateway_spend : reported_gateway_spend option [@default None]
    (** Optional gateway-reported spend of this request. *)
  }
[@@deriving show, yojson]

type api_usage =
  { input_tokens : int
  ; output_tokens : int
  ; cache_creation_input_tokens : int
  ; cache_read_input_tokens : int
  ; cost_usd : float option
  }
[@@deriving show, yojson]

let empty_delta_usage : delta_usage =
  { input_tokens = None
  ; output_tokens = None
  ; cache_creation_input_tokens = None
  ; cache_read_input_tokens = None
  ; input_snapshot = false
  ; output_snapshot = false
  ; cache_read_snapshot = false
  ; cache_write_updates = []
  ; cache_snapshot = false
  ; cost_usd = None
  ; reasoning_tokens = None
  ; cache_write_lifetime = None
  ; cache_write_breakdown = None
  ; gateway_spend = None
  }
;;

let delta_usage_of_api_usage (u : api_usage) : delta_usage =
  { empty_delta_usage with
    input_tokens = Some u.input_tokens
  ; output_tokens = Some u.output_tokens
  ; cache_creation_input_tokens = Some u.cache_creation_input_tokens
  ; cache_read_input_tokens = Some u.cache_read_input_tokens
  ; cost_usd = u.cost_usd
  }
;;

(** Provider-reported inference timing from a single API call.
    llama-server populates all fields; cloud providers return [None]. *)
type inference_timings =
  { prompt_n : int option
  ; prompt_ms : float option
  ; prompt_per_second : float option
  ; predicted_n : int option
  ; predicted_ms : float option
  ; predicted_per_second : float option
  ; cache_n : int option
  }
[@@deriving show, yojson]

(** The provider wire field that carries one output-token decision.  This is an
    envelope identity, not a provider brand: providers using an
    OpenAI-compatible endpoint share the matching OpenAI envelope. *)
type output_token_envelope = Output_token_wire_internal.envelope =
  | Openai_chat_max_tokens
  | Openai_responses_max_output_tokens
  | Anthropic_messages_max_tokens
  | Gemini_generation_config_max_output_tokens
  | Ollama_options_num_predict

type output_token_policy = Output_token_wire_internal.policy =
  | Omitted
  | Explicit
  | Explicit_clamped
  | Required_catalog_fallback
  | Required_capability_override_fallback

type output_token_ceiling_source = Output_token_wire_internal.ceiling_source =
  | Catalog_model
  | Declared_capability_override
  | Provider_default

let pp_output_token_envelope = Output_token_wire_internal.pp_envelope
let show_output_token_envelope = Output_token_wire_internal.show_envelope
let equal_output_token_envelope = Output_token_wire_internal.equal_envelope
let pp_output_token_policy = Output_token_wire_internal.pp_policy
let show_output_token_policy = Output_token_wire_internal.show_policy
let equal_output_token_policy = Output_token_wire_internal.equal_policy
let pp_output_token_ceiling_source = Output_token_wire_internal.pp_ceiling_source
let show_output_token_ceiling_source = Output_token_wire_internal.show_ceiling_source
let equal_output_token_ceiling_source = Output_token_wire_internal.equal_ceiling_source
let output_token_envelope_to_yojson = Output_token_wire_internal.envelope_to_yojson
let output_token_policy_to_yojson = Output_token_wire_internal.policy_to_yojson
let output_token_policy_of_yojson = Output_token_wire_internal.policy_of_yojson

let output_token_ceiling_source_to_yojson =
  Output_token_wire_internal.ceiling_source_to_yojson
;;

type output_token_ceiling = Output_token_wire_internal.ceiling =
  { value : int
  ; source : output_token_ceiling_source
  }
[@@deriving show, eq]

let output_token_ceiling = Output_token_wire_internal.ceiling

type output_token_receipt = Output_token_wire_internal.receipt

type required_output_token_error = Output_token_wire_internal.required_error =
  | Required_output_token_ceiling_missing
[@@deriving show, eq]

let optional_output_token_receipt = Output_token_wire_internal.optional_receipt
let required_output_token_receipt = Output_token_wire_internal.required_receipt
let output_token_receipt_envelope = Output_token_wire_internal.receipt_envelope
let output_token_receipt_requested = Output_token_wire_internal.receipt_requested
let output_token_receipt_effective = Output_token_wire_internal.receipt_effective
let output_token_receipt_policy = Output_token_wire_internal.receipt_policy
let output_token_receipt_ceiling = Output_token_wire_internal.receipt_ceiling

let output_token_receipt_ceiling_source =
  Output_token_wire_internal.receipt_ceiling_source
;;

let output_token_receipt_to_yojson = Output_token_wire_internal.receipt_to_yojson
let output_token_receipt_of_yojson = Output_token_wire_internal.receipt_of_yojson
let equal_output_token_receipt = Output_token_wire_internal.equal_receipt

(** Native Responses output-item boundaries, referencing the existing content
    partition rather than copying provider payloads. No phase belongs to the
    flattened canonical assistant message. *)
module Inline_content_replay = struct
  type t = { raw_content : string; block_indices : int list }
  [@@deriving show, yojson]
  let metadata_key = "chat.inline_content_replay"
  let remove_metadata metadata = List.filter (fun (key, _) -> key <> metadata_key) metadata

  (* Join each same-channel run once. Empty segments and channel boundaries
     remain significant even when the concatenated bytes are equal. *)
  let normalize pieces =
    let open Inline_reasoning_split in
    let rec loop acc = function
      | Text first :: rest -> text acc [first] rest
      | Reasoning first :: rest -> reasoning acc [first] rest
      | [] -> List.rev acc
    and text acc chunks = function
      | Text value :: rest -> text acc (value :: chunks) rest
      | ([] | Reasoning _ :: _) as rest -> loop (Text (join chunks) :: acc) rest
    and reasoning acc chunks = function
      | Reasoning value :: rest -> reasoning acc (value :: chunks) rest
      | ([] | Text _ :: _) as rest -> loop (Reasoning (join chunks) :: acc) rest
    and join chunks = String.concat "" (List.rev chunks)
    in
    match pieces with [] | [_] -> pieces | _ :: _ :: _ -> loop [] pieces

  (* Index only the actual content. A malformed source position cannot
     size the array, and a repeated position keeps its first occurrence. *)
  let positions length indices =
    let found = Array.make length None in
    List.iteri (fun position index ->
      if index >= 0 && index < length && Option.is_none found.(index) then
        found.(index) <- Some position) indices;
    found

  let make ~content ~raw_content ~block_indices =
    let blocks = Array.of_list content in
    let rec collect previous pieces = function
      | [] ->
        if normalize (List.rev pieces) = normalize (Inline_reasoning_split.segments raw_content)
        then Ok {raw_content; block_indices}
        else Error "inline_content_replay:carrier_mismatch"
      | index :: rest ->
        if index <= previous || index < 0 || index >= Array.length blocks then
          Error "inline_content_replay:invalid_block_identity"
        else match blocks.(index) with
          | Text text -> collect index (Inline_reasoning_split.Text text :: pieces) rest
          | Thinking {content; signature=None} ->
            collect index (Inline_reasoning_split.Reasoning content :: pieces) rest
          | Thinking {signature=Some _;_} | ReasoningDetails _ | RedactedThinking _
          | ToolUse _ | ToolReference _ | ToolResult _ | Image _ | Document _ | Audio _ ->
            Error "inline_content_replay:invalid_content_kind"
    in
    let selected = positions (Array.length blocks) block_indices in
    let rec covered index =
      if index = Array.length blocks then true
      else match blocks.(index) with
        | Text _ -> Option.is_some selected.(index) && covered (index + 1)
        | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _ | ToolReference _ ->
          covered (index + 1)
        | ToolResult _ | Image _ | Document _ | Audio _ -> false
    in
    if covered 0 then collect (-1) [] block_indices
    else Error "inline_content_replay:uncovered_content"

  let metadata replay = metadata_key, to_yojson replay
  let of_metadata ~content metadata =
    match List.filter (fun (key, _) -> key = metadata_key) metadata with
    | [] -> Ok None
    | [(_, json)] ->
      (match of_yojson json with
       | Error _ -> Error "inline_content_replay:invalid_metadata"
       | Ok {raw_content;block_indices} ->
         Result.map Option.some (make ~content ~raw_content ~block_indices))
    | _ :: _ -> Error "inline_content_replay:duplicate_metadata"

  let retain_validated ~original_content ~content ~retained_indices replay =
    let indices = positions (List.length original_content) retained_indices in
    let rec remap acc = function
      | [] -> Some (List.rev acc)
      | original :: rest ->
        (match indices.(original) with
         | None -> None
         | Some index -> remap (index :: acc) rest)
    in
    match remap [] replay.block_indices with
    | None -> Ok None
    | Some block_indices -> Result.map Option.some
        (make ~content ~raw_content:replay.raw_content ~block_indices)

  let retain ~original_content ~content ~retained_indices replay =
    Result.bind (make ~content:original_content ~raw_content:replay.raw_content
      ~block_indices:replay.block_indices)
      (retain_validated ~original_content ~content ~retained_indices)

  let replace_metadata metadata = function
    | None -> remove_metadata metadata
    | Some replay -> (metadata_key, to_yojson replay) :: remove_metadata metadata

  let retain_metadata ~original_content ~content ~retained_indices metadata =
    match of_metadata ~content:original_content metadata with
    | Error _ as error -> error
    | Ok None -> Ok metadata
    | Ok (Some replay) ->
      Result.map (replace_metadata metadata)
        (retain_validated ~original_content ~content ~retained_indices replay)

end

module Response_replay = struct
  type phase = Absent | Null | Commentary | Final_answer
  [@@deriving show, yojson]

  type kind = Message of phase | Reasoning | Function_call | Image_generation
  [@@deriving show, yojson]

  type group = { kind : kind; content_count : int }
  [@@deriving show, yojson]

  type t = group list [@@deriving show, yojson]

  let metadata_key = "openai.responses.output_items"

  let phase_of_fields fields =
    match List.filter (fun (key, _) -> String.equal key "phase") fields with
    | [] -> Ok Absent
    | [(_, `Null)] -> Ok Null
    | [(_, `String "commentary")] -> Ok Commentary
    | [(_, `String "final_answer")] -> Ok Final_answer
    | [_] -> Error "responses_replay:unsupported_phase"
    | _ :: _ -> Error "responses_replay:duplicate_phase"
  ;;

  let phase_fields = function
    | Absent -> []
    | Null -> ["phase", `Null]
    | Commentary -> ["phase", `String "commentary"]
    | Final_answer -> ["phase", `String "final_answer"]
  ;;

  let content_matches kind = function
    | Text _ ->
      (match kind with Message _ -> true | Reasoning | Function_call | Image_generation -> false)
    | Thinking _ | ReasoningDetails _ | RedactedThinking _ ->
      (match kind with Reasoning -> true | Message _ | Function_call | Image_generation -> false)
    | ToolUse _ ->
      (match kind with Function_call -> true | Message _ | Reasoning | Image_generation -> false)
    | Image _ ->
      (match kind with Image_generation -> true | Message _ | Reasoning | Function_call -> false)
    | ToolReference _ | ToolResult _ | Document _ | Audio _ -> false
  ;;

  (* Validation and materialization must consume exactly the same blocks.
     The validator carries unit instead of constructing discarded partitions. *)
  let fold_groups ~content groups ~initial ~empty ~part ~finish =
    let rec loop acc blocks = function
      | [] -> if blocks = [] then Ok acc else Error "responses_replay:content_partition_long"
      | {kind; content_count} :: rest ->
        if content_count < 0 then Error "responses_replay:negative_content_count"
        else if (match kind with Message _ -> false | Reasoning | Function_call | Image_generation -> content_count <> 1)
        then Error "responses_replay:non_message_cardinality"
        else take acc kind rest content_count empty blocks
    and take acc kind rest remaining item blocks =
      if remaining = 0 then loop (finish acc kind item) blocks rest
      else match blocks with
        | block :: tail when content_matches kind block ->
          take acc kind rest (remaining - 1) (part item block) tail
        | _ :: _ -> Error "responses_replay:content_kind_mismatch"
        | [] -> Error "responses_replay:content_partition_short"
    in
    loop initial content groups
  ;;

  let partition ~content groups =
    fold_groups ~content groups ~initial:[] ~empty:[]
      ~part:(fun item block -> block :: item)
      ~finish:(fun acc kind item -> (kind, List.rev item) :: acc)
    |> Result.map List.rev
  ;;

  let make ~content groups =
    fold_groups ~content groups ~initial:groups ~empty:()
      ~part:(fun () _ -> ()) ~finish:(fun acc _ () -> acc)
  ;;

  let metadata replay = metadata_key, to_yojson replay

  let of_metadata ~content metadata =
    match List.filter (fun (key, _) -> String.equal key metadata_key) metadata with
    | [] -> Ok None
    | [(_, json)] ->
      (match of_yojson json with
       | Error _ -> Error "responses_replay:invalid_metadata"
       | Ok groups -> Result.map Option.some (make ~content groups))
    | _ :: _ -> Error "responses_replay:duplicate_metadata"
  ;;

  (* Admission owns these source positions, so normalization does not need to
     recover identity from provider names, text or structurally equal blocks. *)
  let retain_validated ~content ~retained_indices groups =
    let rec counts offset positions acc = function
      | [] -> if positions = [] then make ~content (List.rev acc)
        else Error "responses_replay:retained_index_out_of_range"
      | ({content_count; _} as group) :: rest ->
        let boundary = offset + content_count in
        let rec consume previous count = function
          | index :: tail when index < boundary ->
            if index < offset || index <= previous then Error "responses_replay:invalid_retained_index"
            else consume index (count + 1) tail
          | remaining -> Ok (count, remaining)
        in
        match consume (offset - 1) 0 positions with
          | Error _ as error -> error
          | Ok (count, remaining) ->
            let acc = match group.kind with
              | Message _ -> {group with content_count = count} :: acc
              | (Reasoning | Function_call | Image_generation) when count = 0 -> acc
              | Reasoning | Function_call | Image_generation -> {group with content_count = count} :: acc
            in
            counts boundary remaining acc rest
    in
    counts 0 retained_indices [] groups
  ;;

  let retain ~original_content ~content ~retained_indices groups =
    Result.bind (make ~content:original_content groups)
      (retain_validated ~content ~retained_indices)
  ;;

  let replace_metadata metadata replay =
    List.map (fun (key, value) ->
      if String.equal key metadata_key then key, to_yojson replay else key, value) metadata
  ;;

  let retain_metadata ~original_content ~content ~retained_indices metadata =
    let open Result.Syntax in
    let* metadata = Inline_content_replay.retain_metadata
        ~original_content ~content ~retained_indices metadata in
    match of_metadata ~content:original_content metadata with
    | Error _ as error -> error
    | Ok None -> Ok metadata
    | Ok (Some replay) ->
      Result.map (replace_metadata metadata)
        (retain_validated ~content ~retained_indices replay)
  ;;
end

module Message_replay = struct
  type 'source t =
    { message : 'source message_with
    ; inline : Inline_content_replay.t option
    ; groups : Response_replay.t option
    }

  let check (message : _ message_with) =
    let content = message.content in
    match Inline_content_replay.of_metadata ~content message.metadata with
    | Error _ as error -> error
    | Ok (Some _) when message.role <> Assistant -> Error "inline_content_replay:non_assistant"
    | Ok inline ->
      (match Response_replay.of_metadata ~content message.metadata with
       | Error _ as error -> error
       | Ok (Some _) when message.role <> Assistant -> Error "responses_replay:non_assistant"
       | Ok groups -> Ok {message; inline; groups})
  ;;

  let unchanged ~keep_inline {message; inline; groups} =
    let metadata =
      match inline with
      | None -> message.metadata
      | Some _ ->
        Inline_content_replay.replace_metadata message.metadata
          (if keep_inline then inline else None)
    in
    match groups with
    | Some replay -> {message with metadata = Response_replay.replace_metadata metadata replay}
    | None -> if Option.is_none inline then message else {message with metadata}
  ;;

  let filter_blocks ~keep content =
    let rec loop index blocks indices = function
      | [] -> List.rev blocks, List.rev indices
      | block :: rest ->
        if keep block then loop (index + 1) (block :: blocks) (index :: indices) rest
        else loop (index + 1) blocks indices rest
    in
    loop 0 [] [] content
  ;;

  let filter_without_inline ~keep {message; inline; groups} =
    let metadata = match inline with
      | None -> message.metadata
      | Some _ -> Inline_content_replay.remove_metadata message.metadata
    in
    match groups with
    | None -> Ok {message with content = List.filter keep message.content; metadata}
    | Some groups ->
      let content, retained_indices = filter_blocks ~keep message.content in
      Result.map (fun groups ->
        {message with content; metadata = Response_replay.replace_metadata metadata groups})
        (Response_replay.retain_validated ~content ~retained_indices groups)
  ;;
end

type reported_model =
  | Provider_reported_model of string
  | Provider_model_not_reported
  | Unpaired_stream_model of string
  | Conflicting_stream_models
[@@deriving show, yojson]

type reported_token_usage =
  { reported_input_tokens : int option
  ; reported_output_tokens : int option
  }
[@@deriving show, yojson]

type reported_cache_usage =
  { cache_creation_input_tokens : int option
  ; cache_read_input_tokens : int option
  }
[@@deriving show, yojson]

type pricing_issue =
  | Cache_creation
  | Cache_read
  | Invalid_pricing
  | Inconsistent_token_counts
  | Unreported_token_counts
  | Invalid_provider_charge
  | Unrepresentable_cost
[@@deriving show, yojson]

let pricing_issue_code = function
  | Cache_creation -> "cache_creation"
  | Cache_read -> "cache_read"
  | Invalid_pricing -> "invalid_pricing"
  | Inconsistent_token_counts -> "inconsistent_token_counts"
  | Unreported_token_counts -> "unreported_token_counts"
  | Invalid_provider_charge -> "invalid_provider_charge"
  | Unrepresentable_cost -> "unrepresentable_cost"
;;

type inference_telemetry =
  { system_fingerprint : string option
  ; timings : inference_timings option
  ; reasoning_tokens : int option
  ; request_latency_ms : int option
  ; peak_memory_gb : float option
  ; provider_kind : Provider_kind.t option
  ; reasoning_effort : string option
  ; canonical_model_id : string option
  ; reported_model : reported_model option [@default None]
  ; reported_token_usage : reported_token_usage option [@default None]
  ; invalid_cache_partition : bool [@default false]
    (** An explicitly malformed provider input or cache write count. *)
  ; reported_cache_usage : reported_cache_usage option [@default None]
  ; reported_gateway_spend : reported_gateway_spend option [@default None]
  ; reasoning_source : Reasoning_source.t option
  ; reasoning_prefix : Reasoning_prefix.t option [@default None]
  ; inline_content_replay : Inline_content_replay.t option [@default None]
  ; response_replay : Response_replay.t option [@default None]
  ; effective_context_window : int option
  ; cache_write_lifetime : cache_write_lifetime option [@default None]
  ; cache_default_ttl : cache_default_ttl option [@default None]
  ; cache_write_breakdown : cache_write_breakdown option [@default None]
  ; pricing_issues : pricing_issue list [@default []]
  ; provider_internal_action_count : int option
  ; ttfrc_ms : float option
  ; prefill_ms : float option
  ; upstream_provider : string option [@default None]
  ; total_token_mismatch : (int * int) option [@default None]
    (** [(expected, reported)] when a provider's own total token count
        disagrees with the sum this backend assumes. Gemini reports
        [usageMetadata.totalTokenCount] beside [promptTokenCount],
        [candidatesTokenCount] and [thoughtsTokenCount]; the backend folds
        thoughts into [output_tokens], which assumes the provider counts them
        outside [candidatesTokenCount]. That is a convention, not a documented
        guarantee, so the verdict is carried here for a caller to record. It
        never changes [usage] or cost. *)
  ; tool_use_prompt_tokens : int option [@default None]
  }
[@@deriving show, yojson]

let default_inference_telemetry : inference_telemetry =
  { system_fingerprint = None
  ; timings = None
  ; reasoning_tokens = None
  ; request_latency_ms = None
  ; peak_memory_gb = None
  ; provider_kind = None
  ; reasoning_effort = None
  ; canonical_model_id = None
  ; reported_model = None
  ; reported_token_usage = None
  ; invalid_cache_partition = false
  ; reported_cache_usage = None
  ; reported_gateway_spend = None
  ; reasoning_source = None
  ; reasoning_prefix = None
  ; inline_content_replay = None
  ; response_replay = None
  ; effective_context_window = None
  ; cache_write_lifetime = None
  ; cache_default_ttl = None
  ; cache_write_breakdown = None
  ; pricing_issues = []
  ; provider_internal_action_count = None
  ; ttfrc_ms = None
  ; prefill_ms = None
  ; upstream_provider = None
  ; total_token_mismatch = None
  ; tool_use_prompt_tokens = None
  }
;;

let with_reported_model ~model telemetry =
  let telemetry = Option.value ~default:default_inference_telemetry telemetry in
  { telemetry with reported_model = Some
      (if String.trim model = "" then Provider_model_not_reported else Provider_reported_model model) }

let with_reported_cache_usage
      ~cache_creation_input_tokens
      ~cache_read_input_tokens
      telemetry
  =
  let telemetry = Option.value ~default:default_inference_telemetry telemetry in
  { telemetry with
    reported_cache_usage =
      Some { cache_creation_input_tokens; cache_read_input_tokens }
  }
;;

type tool_argument_piece =
  | Argument_delta of int
  | Argument_snapshot of int
[@@deriving show, yojson]

type tool_argument_assembly =
  { last_pieces : tool_argument_piece list
  ; piece_count : int
  }
[@@deriving show, yojson]

let tool_argument_assembly_to_string { last_pieces; piece_count } =
  let pieces =
    last_pieces
    |> List.map (function
      | Argument_delta bytes -> Printf.sprintf "delta:%d" bytes
      | Argument_snapshot bytes -> Printf.sprintf "snapshot:%d" bytes)
    |> String.concat ","
  in
  match piece_count - List.length last_pieces with
  | 0 -> pieces
  | omitted -> Printf.sprintf "omitted:%d,%s" omitted pieces
;;

type unreadable_tool_use =
  { tool_use_id : string
  ; tool_name : string
  ; tool_use_ordinal : int
  ; arguments : string
  ; arguments_problem : Tool_call_input.parse_error
  ; arguments_assembly : tool_argument_assembly option
  }
[@@deriving show, yojson]

(** API response *)
type api_response =
  { id : string
  ; model : string
  ; stop_reason : stop_reason
  ; content : content_block list
  ; unreadable_tool_uses : unreadable_tool_use list
  ; usage : api_usage option
  ; telemetry : inference_telemetry option
  }
[@@deriving show]

let observed_model (response : api_response) =
  Option.bind response.telemetry (fun telemetry -> telemetry.reported_model)
;;

let nonblank_model id = if String.trim id = "" then None else Some id

let reported_model_id response =
  match observed_model response with
  | Some (Provider_reported_model id) -> nonblank_model id
  | Some (Provider_model_not_reported | Unpaired_stream_model _ | Conflicting_stream_models)
  | None -> None
;;

let usage_model_id response =
  match observed_model response with
  | Some (Provider_reported_model id | Unpaired_stream_model id) -> nonblank_model id
  | Some (Provider_model_not_reported | Conflicting_stream_models) | None -> None
;;

let token_observation ~(usage : api_usage option) ~(telemetry : inference_telemetry option) =
  match telemetry, usage with
  | Some { reported_token_usage = Some reported; _ }, _ -> reported
  | _, Some usage ->
    { reported_input_tokens = Some usage.input_tokens
    ; reported_output_tokens = Some usage.output_tokens }
  | _, None -> { reported_input_tokens = None; reported_output_tokens = None }
;;

let reported_tokens_of_usage ~usage ~telemetry =
  let valid = function Some n when n >= 0 -> Some n | Some _ | None -> None in
  let observed = token_observation ~usage ~telemetry in
  { reported_input_tokens = valid observed.reported_input_tokens
  ; reported_output_tokens = valid observed.reported_output_tokens }
;;

type throughput =
  | Native_decode of float
  | Timed_decode of float
  | Request_average of float

let reported_tokens (resp : api_response) =
  reported_tokens_of_usage ~usage:resp.usage ~telemetry:resp.telemetry
;;

let tokens_per_second ~tokens ~ms =
  match tokens, ms with
  | Some n, Some elapsed when n >= 0 && elapsed > 0. && Float.is_finite elapsed ->
    let rate = float_of_int n *. 1000. /. elapsed in
    if Float.is_finite rate then Some rate else None
  | _ -> None
;;

let observed_throughput ~output_tokens ~request_ms (telemetry : inference_telemetry option) =
  let request () =
    Option.map (fun x -> Request_average x) (tokens_per_second ~tokens:output_tokens ~ms:request_ms)
  in
  match telemetry with
  | None | Some { timings = None; _ } -> request ()
  | Some { timings = Some t; provider_kind; _ } ->
    (* The Ollama adapter computes its compatibility rate from the native
       count and duration. Keep its origin even if the rate is present. *)
    match t.predicted_per_second with
    | Some x when Float.is_finite x && x >= 0. && provider_kind <> Some Provider_kind.Ollama ->
      Some (Native_decode x)
    | Some _ | None ->
      match tokens_per_second ~tokens:t.predicted_n ~ms:t.predicted_ms with
      | Some x -> Some (Timed_decode x)
      | None -> request ()
;;

let bounded_cache_read ~input ~read ~write =
  Option.map (fun (c : Prompt_cache_counts.t) -> c.read)
    (Prompt_cache_counts.make ~input ~read ~write)
;;

let cache_read_from_timing ~input_tokens ~cache_n =
  Option.bind input_tokens (fun input -> bounded_cache_read ~input ~read:cache_n ~write:None)
;;

type cache_partition =
  | Cache_unreported
  | Cache_reported of reported_cache_usage
  | Cache_rejected of reported_cache_usage option

let cache_partition ~input_tokens (telemetry : inference_telemetry option) =
  match telemetry with
  | None -> Cache_unreported
  | Some t ->
    (* A stream replay can retain the typed rejection in the allocation
       even though no integer write count survived the failed parse. *)
    if t.invalid_cache_partition
       || Option.exists
            (fun (allocation : cache_write_breakdown) ->
              List.mem Write_total allocation.rejected_fields)
            t.cache_write_breakdown
    then Cache_rejected t.reported_cache_usage
    else match t.reported_cache_usage with
      | Some reported ->
        if Prompt_cache_counts.consistent ~input:input_tokens
             ~read:reported.cache_read_input_tokens ~write:reported.cache_creation_input_tokens
        then Cache_reported reported
        else Cache_rejected (Some reported)
      | None -> Cache_unreported
;;

let cache_hit (response : api_response) =
  let observation = token_observation ~usage:response.usage ~telemetry:response.telemetry in
  let input = observation.reported_input_tokens in
  let count =
    match cache_partition ~input_tokens:input response.telemetry with
    | Cache_rejected _ -> None
    | Cache_reported reported -> reported.cache_read_input_tokens
    | Cache_unreported ->
      let read =
        match response.telemetry with
        | Some { timings = Some { cache_n = Some _ as count; _ }; _ } -> count
        | Some _ | None ->
          (* Older typed transports provide only the inclusive usage.
             Their zero-filled field cannot distinguish a missing count. *)
          match response.usage with
          | Some usage when usage.cache_read_input_tokens > 0 -> Some usage.cache_read_input_tokens
          | Some _ | None -> None
      in
      let write = Option.map (fun (u : api_usage) -> u.cache_creation_input_tokens) response.usage in
      Option.bind input (fun input -> bounded_cache_read ~input ~read ~write)
  in
  match count with
  | Some n when n >= 0 -> Some (n > 0)
  | Some _ | None -> None
;;

let attributed_cache_usage (response : api_response) : reported_cache_usage =
  let counts = token_observation ~usage:response.usage ~telemetry:response.telemetry in
  match cache_partition ~input_tokens:counts.reported_input_tokens response.telemetry with
  | Cache_reported reported
    when Option.exists
           (fun (u : api_usage) -> counts.reported_input_tokens = Some u.input_tokens)
           response.usage ->
    reported
  | Cache_reported _ | Cache_unreported | Cache_rejected _ ->
    { cache_creation_input_tokens = None; cache_read_input_tokens = None }
;;

let reported_cache_creation_input_tokens (resp : api_response) =
  match resp.usage, resp.telemetry with
  | Some _, Some { reported_cache_usage = Some reported; _ } ->
    reported.cache_creation_input_tokens
  | None, _ | Some _, (Some { reported_cache_usage = None; _ } | None) -> None
;;

let reported_cache_read_input_tokens (resp : api_response) =
  match resp.usage, resp.telemetry with
  | Some _, Some { reported_cache_usage = Some reported; _ } ->
    reported.cache_read_input_tokens
  | None, _ | Some _, (Some { reported_cache_usage = None; _ } | None) -> None
;;

let retain_response_content ~retained_indices ~content (response : api_response) =
  let open Result.Syntax in
  match response.telemetry with
  | None -> Ok {response with content}
  | Some telemetry ->
    let* response_replay = match telemetry.response_replay with
      | None -> Ok None
      | Some replay -> Result.map Option.some
          (Response_replay.retain ~original_content:response.content ~content ~retained_indices replay) in
    let* inline_content_replay = match telemetry.inline_content_replay with
      | None -> Ok None
      | Some replay -> Inline_content_replay.retain
          ~original_content:response.content ~content ~retained_indices replay in
    Ok {response with content;telemetry=Some {telemetry with response_replay;inline_content_replay}}
;;

type assistant_message_error =
  | Reasoning_source_telemetry_missing
  | Reasoning_source_missing
  | Invalid_response_replay of string
[@@deriving show]

let content_has_reasoning_artifact content =
  List.exists
    (function
      | Thinking _ | ReasoningDetails _ | RedactedThinking _ -> true
      | Text _ | ToolUse _ | ToolReference _ | ToolResult _ | Image _ | Document _ | Audio _ -> false)
    content
;;

let rec content_has_image content =
  List.exists
    (function
      | Image _ -> true
      | ToolResult { content_blocks = Some blocks; _ } -> content_has_image blocks
      | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
      | ToolReference _ | ToolResult { content_blocks = None; _ } | Document _ | Audio _ -> false)
    content
;;

let assistant_message_of_response (response : api_response) =
  let message metadata =
    { origin = Conversation;  role = Assistant
    ; content = response.content
    ; name = None
    ; tool_call_id = None
    ; metadata
    }
  in
  let replay_metadata =
    match Option.bind response.telemetry (fun telemetry -> telemetry.response_replay) with
    | None -> Ok []
    | Some replay ->
      (match Response_replay.make ~content:response.content replay with
       | Error detail -> Error (Invalid_response_replay detail)
       | Ok replay -> Ok [Response_replay.metadata replay])
  in
  let replay_metadata = Result.bind replay_metadata (fun metadata ->
    match Option.bind response.telemetry (fun telemetry -> telemetry.inline_content_replay) with
    | None -> Ok metadata
    | Some {Inline_content_replay.raw_content;block_indices} ->
      (match Inline_content_replay.make ~content:response.content ~raw_content ~block_indices with
       | Error detail -> Error (Invalid_response_replay detail)
       | Ok replay -> Ok (Inline_content_replay.metadata replay :: metadata))) in
  match replay_metadata with
  | Error _ as error -> error
  | Ok metadata ->
    if not (content_has_reasoning_artifact response.content)
       && Option.bind response.telemetry (fun telemetry -> telemetry.inline_content_replay) = None
    then Ok (message metadata)
    else (
      match response.telemetry with
      | None -> Error Reasoning_source_telemetry_missing
      | Some { reasoning_source = None; _ } -> Error Reasoning_source_missing
      | Some { reasoning_source = Some source; reasoning_prefix; _ } ->
        let metadata = Reasoning_source.metadata source @ metadata in
        let metadata =
          match reasoning_prefix with
          | None -> metadata
          | Some prefix -> Reasoning_prefix.metadata prefix @ metadata
        in
        Ok (message metadata))
;;

(** {1 SSE Streaming Types} *)

type content_delta =
  | TextDelta of string
  | TextSnapshot of string
  (** A complete text value at this content-block index. Unlike [TextDelta],
          this constructor explicitly authorizes exact-prefix reconciliation:
          the canonical stream state emits only the unseen suffix and suppresses
          an equal/older replay. Producers must never label an ordinary
          incremental chunk as a snapshot. *)
  | ThinkingDelta of string
  | ThinkingSnapshot of string
  (** Complete unsigned plaintext after provider-native channel reconciliation.
      Replaces previous thinking text, including a superseded summary; never
      an incremental fragment or permission to rewrite signed reasoning. *)
  | ThinkingSignatureDelta of string
  | RedactedThinkingSnapshot of string
  (** Provider-authorized final opaque reasoning carrier replacing an open,
      unsigned thinking block at the same index. This is a one-way transition,
      not permission to replace a content block with another header. *)
  | ReasoningDetailsDelta of
      { reasoning_content : string option
      ; details : reasoning_detail list
      }
  | InputJsonDelta of string
  (** Incremental fragment of a tool-call arguments JSON string. The
          accumulator appends successive fragments to the block buffer. *)
  | InputJsonSnapshot of string
  (** A whole tool-call arguments value serialized in a single delta, used
          by providers that stream [arguments] as a JSON object/array instead of
          string fragments. The accumulator replaces the block buffer rather
          than appending, so a provider that re-emits the same complete value
          does not concatenate it into invalid JSON (e.g.
          [{"limit":10}{"limit":10}]). *)
  | MediaDelta of
      { media_type : string
      ; source : media_source
      }
  (** A chunk of a streamed media (image/document/audio) content block.
            Carries the block-level [media_type] and a [source] whose payload is
            this chunk, so the SSE layer needs no new {!ContentBlockStart}
            fields; the accumulator records [media_type] (idempotent across
            chunks) and collects each chunk with {!media_chunks_add}. *)

(* See types.mli: a 429 or 5xx an OpenAI-compatible provider declared inside a
   response it had already accepted, and only its error object as the body. *)
type provider_status =
  { status : int
  ; error_body : string
  }

type provider_report =
  | Provider_stated
  | Unstated_errored_choice

type prompt_progress =
  | Processing_prompt of
      { response_id : string
      ; processed_tokens : int
      ; total_tokens : int
      }
  | Prompt_progress_superseded
    (** The pipeline selected a narrower candidate after the current request
        was refused. Its progress can no longer describe the active request. *)

type response_output_item =
  | Replay_item of Response_replay.kind * int list
  | Incomplete_function_call of int

type sse_event =
  | MessageStart of
      { id : string
      ; model : string
      ; usage : api_usage option
      }
  | ContentBlockStart of
      { index : int
      ; content_type : string
      ; tool_id : string option
      ; tool_name : string option
      }
  | ContentBlockDelta of
      { index : int
      ; delta : content_delta
      }
  | ContentBlockStop of { index : int }
  | MessageDelta of
      { stop_reason : stop_reason option
      ; usage : delta_usage option
      }
  | PromptProgress of prompt_progress
  (** An observation of prompt processing or its scope ending. Neither
      establishes that the first output token has arrived. *)
  | InlineContentReplay of { raw_content : string; block_indices : int list }
  | ResponsesOutputItems of response_output_item list
  (** Terminal native item grouping, referencing canonical stream block indices.
      This carries no text, tool arguments or provider response payload. *)
  | MessageStop
  | Ping
  | SSEError of
      { message : string
      ; error_type : string option
        (** Provider error-object [type] (e.g. ["rate_limit_exceeded"]),
                the streaming-time discriminator. Lets a mid-stream error
                converge onto the same classification path as an initial HTTP
                error instead of collapsing to [NetworkError {Unknown}].
                [None] when the provider omits it. *)
      ; provider_status : provider_status option
        (** The provider condition declared inside the envelope, since the
                stream's own [200] is already on the wire. [None] when the
                envelope declares none. *)
      ; report : provider_report
        (** Whether an error object arrived at all. A choice that finished
                with [error] and carried none says so here; the fields above
                are then what the reader supplied, not what the provider
                said. *)
      ; raw : string
        (** Original error payload JSON, carried verbatim for diagnostics.
                It is the whole chunk: a declared provider condition is
                classified from [provider_status]'s [error_body], not from
                this payload. *)
      }
  | NDJSONError of
      { message : string
      ; error_type : string option
      ; raw : string
      }
  | SSEParseFailed of
      { raw : string
      ; reason : string
      }
  | SSEUndeclaredReasoningMember of
      { declared : string
      ; member : string
      ; raw : string
      }
  | NDJSONParseFailed of
      { raw : string
      ; reason : string
      }
  | SSEUnknownEventType of
      { event_type : string
      ; raw : string
      }
  | SSEUnsupportedPart of
      { provider_kind : Provider_kind.t
      ; part : string
      ; raw : string
      }
  | SSEUnsupportedResponse of
      { provider_kind : Provider_kind.t
      ; response : string
      ; raw : string
      }
  | Connected
  | Timeout of string
  | StreamIncomplete of { reason : string }

let undeclared_reasoning_member_reason ~declared ~member =
  Printf.sprintf "undeclared_reasoning_member:%s:declared:%s" member declared
;;

let sse_event_starts_answer = function
  | Connected | Ping | MessageStart _ | PromptProgress _ | Timeout _
  (* Token counts, which some providers repeat with every chunk. *)
  | MessageDelta { stop_reason = None; _ }
  | ContentBlockStart
      { content_type = "thinking" | "redacted_thinking" | "reasoning_details"; _ }
  | ContentBlockDelta
      { delta =
          ( ThinkingDelta _ | ThinkingSnapshot _ | ThinkingSignatureDelta _
          | RedactedThinkingSnapshot _ | ReasoningDetailsDelta _ )
      ; _
      }
  (* It ends a block whose start or deltas were judged above. *)
  | ContentBlockStop _ -> false
  | ContentBlockStart _
  | ContentBlockDelta
      { delta =
          ( TextDelta _ | TextSnapshot _ | InputJsonDelta _ | InputJsonSnapshot _
          | MediaDelta _ )
      ; _
      }
  | MessageDelta { stop_reason = Some _; _ }
  | InlineContentReplay _ | ResponsesOutputItems _ | MessageStop
  | SSEError _ | NDJSONError _ | SSEParseFailed _ | SSEUndeclaredReasoningMember _ | NDJSONParseFailed _
  | SSEUnknownEventType _ | SSEUnsupportedPart _ | SSEUnsupportedResponse _
  | StreamIncomplete _ -> true
;;

(** Terminal error captured while accumulating a streaming response.

    The accumulator stores this typed value (not a flattened string). Provider
    envelopes, malformed payloads, unknown events, and incomplete streams are
    preserved as distinct facts at the transport boundary; retry policy is
    decided above AGENT_CORE. This replaces the prior [string] carrier that collapsed
    provider-owned failures into one [NetworkError {Unknown}] bucket. *)
type stream_error =
  | Stream_provider_error of
      { message : string
      ; error_type : string option
      ; provider_status : provider_status option
      ; report : provider_report
      ; raw : string
      }
  | Stream_parse_failed of
      { reason : string
      ; raw : string
      }
  | Stream_ndjson_parse_failed of
      { reason : string
      ; raw : string
      }
  | Stream_incomplete of { reason : string }
  | Stream_unknown_event of
      { event_type : string
      ; raw : string
      }
  | Stream_unsupported_part of
      { provider_kind : Provider_kind.t
      ; part : string
      ; raw : string
      }
  | Stream_unsupported_response of
      { provider_kind : Provider_kind.t
      ; response : string
      ; raw : string
      }

(** Canonical decision for one provider stream event. The stream state machine
    is the sole producer; effect shells and projections consume this closed
    sum instead of redeclaring their own resolution vocabulary. *)
type stream_event_resolution =
  | Stream_event_accepted of sse_event
  | Stream_event_suppressed
  | Stream_event_rejected of stream_error

(** {1 Convenience Constructors}

    Convenience constructors for consumers that work with flat [string]
    messages and need to convert to [content_block list]. *)

(** Create a message with default [None] for optional fields. *)
let make_message ?name ?tool_call_id ?(origin = Conversation) ?(metadata = []) ~role content =
  { role; origin; content; name; tool_call_id; metadata }
;;

(** Create a text content block. *)
let text_block text = Text text

(** Create an image content block. *)
let image_block ~media_type ~source = Image { media_type; source }

(** Create a document content block. *)
let document_block ~media_type ~source = Document { media_type; source }

(** Create an audio content block. *)
let audio_block ~media_type ~source = Audio { media_type; source }

(** Create a text-only message. *)
let text_message role text = make_message ~role [ Text text ]

(** Create a user message from arbitrary content blocks. *)
let user_msg_blocks blocks = make_message ~role:User blocks

(** Create a system message. *)
let system_msg text = text_message System text

(** Create a user message. *)
let user_msg text = text_message User text

(** Create an assistant message. *)
let assistant_msg text = text_message Assistant text

(** Try to parse content as JSON, returning None on failure. *)
let try_parse_json (s : string) : Yojson.Safe.t option =
  if String.length s = 0
  then None
  else (
    match Json_util.from_string_bounded_exn s with
    | json -> Some json
    | exception Yojson.Json_error _ -> None)
;;

(** Create a tool result message.
    When [json] is not provided, attempts to parse [content] as JSON
    so downstream consumers can access structured data without re-parsing. *)
let tool_result_msg ~tool_use_id ~content ?(outcome = Tool_succeeded) ?json () =
  let json =
    match json with
    | Some _ -> json
    | None -> try_parse_json content
  in
  make_message
    ~tool_call_id:tool_use_id
    ~role:Tool
    [ ToolResult { tool_use_id; content; outcome; json; content_blocks = None } ]
;;

(** Extract text from content blocks, concatenating with newlines.
    Drops Thinking, Image, ToolUse, etc. *)
let text_of_content content =
  content
  |> List.filter_map (function
    | Text s -> Some s
    | ToolResult { content; _ } -> Some content
    | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _ | ToolReference _ | Image _
    | Document _ | Audio _ -> None)
  |> String.concat "\n"
;;

(** Extract text from a message. *)
let text_of_message (msg : _ message_with) = text_of_content msg.content

(** Extract text from an api_response. *)
let text_of_response (resp : api_response) = text_of_content resp.content

(** Extract end-user-visible assistant text from content blocks.
    This is intentionally narrower than [text_of_content]: tool results are
    model-visible execution payloads, and Thinking blocks are provider reasoning
    payloads. Neither belongs in an answer-text projection. *)
let visible_text_of_content content =
  content
  |> List.filter_map (function
    | Text s -> Some s
    | Thinking _
    | ReasoningDetails _
    | RedactedThinking _
    | ToolUse _
    | ToolReference _
    | ToolResult _
    | Image _
    | Document _
    | Audio _ -> None)
  |> String.concat "\n"
;;

(** Extract end-user-visible assistant text from an api_response. *)
let visible_text_of_response (resp : api_response) = visible_text_of_content resp.content

(** {1 Usage Helpers} *)

let zero_api_usage =
  { input_tokens = 0
  ; output_tokens = 0
  ; cache_creation_input_tokens = 0
  ; cache_read_input_tokens = 0
  ; cost_usd = None
  }
;;

let usage_of_response (resp : api_response) = resp.usage
let total_tokens (usage : api_usage) = usage.input_tokens + usage.output_tokens

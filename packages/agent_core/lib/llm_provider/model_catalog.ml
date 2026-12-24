(** Dynamic Model Catalog TOML loader. *)

module Result_syntax = struct
  let ( let* ) = Result.bind
end

open Result_syntax

type suggested_client = Claude_code | Codex

type long_context_pricing =
  { threshold_tokens : int
  ; input_per_million : float
  ; output_per_million : float
  }

type model_entry =
  { model_id : Model_identifiers.Model_id.t
  ; suggested_clients : suggested_client list
  ; suggested_client_efforts : Reasoning_effort.t list
  ; base_label : Capability_preset.t option
  ; provider_name : string option
  ; max_context_tokens : int option
  ; serving_constraint : Serving_constraint.t option
  ; max_output_tokens : int option
  ; supports_tools : bool option
  ; supports_tool_choice : bool option
  ; supports_required_tool_choice : bool option
  ; supports_named_tool_choice : bool option
  ; supports_parallel_tool_calls : bool option
  ; supports_function_response_parts : bool option
  ; assistant_tool_content_format : string option
  ; chat_output_budget_field : string option
  ; responses_system_prompt_carrier : string option
  ; tool_schema_conformance : string option
  ; supports_reasoning : bool option
  ; emits_usage_tokens : bool option
  ; accepted_reasoning_efforts : string list option
  ; supports_response_format_json : bool option
  ; supports_structured_output : bool option
  ; json_schema_dialect : Capability_vocab.json_schema_dialect option
  ; supports_multimodal_inputs : bool option
  ; supports_image_input : bool option
  ; supports_audio_input : bool option
  ; supports_video_input : bool option
  ; supports_document_input : bool option
  ; modality_priority : string option
  ; image_output : Capability_vocab.image_output_contract option
  ; task : Capability_vocab.task option
  ; supported_models : string list option
  ; supports_native_streaming : bool option
  ; supports_system_prompt : bool option
  ; supports_assistant_prefill : bool option
  ; supports_prompt_caching : bool option
  ; prompt_cache_wire : string option
  ; supports_explicit_cache_opt_out : bool option
  ; supports_deferred_tool_loading : bool option
  ; supports_top_k : bool option
  ; supports_min_p : bool option
  ; supports_seed : bool option
  ; ignored_sampling_parameters : Capability_vocab.sampling_parameter list option
  ; recommended_temperature : float option
  ; thinking_control_format : Capability_vocab.thinking_control_format option
    (* Typed at the parse boundary (unlike the sibling string-valued format
       fields) because it carries the chat-template thinking token in its
       [Chat_template_token] constructor. The TOML still declares the
       [thinking_control_format] and [thinking_control_token] keys separately;
       [parse_entry] joins them so a [chat_template_token] row without a token —
       or a token without that format — fails closed here. *)
  ; anthropic_thinking_control : Capability_vocab.anthropic_thinking_control option
  ; preserve_thinking_control_format : string option
  ; content_inline_reasoning : string option
  ; reasoning_output_format : string option
  ; reasoning_streaming_format : string option
  ; reasoning_replay : string option
  ; input_per_million : float option
  ; output_per_million : float option
  ; long_context : long_context_pricing option
  ; cache_write_multiplier : float option
  ; cache_write_1h_multiplier : float option
  ; cache_write_12h_multiplier : float option
  ; cache_read_multiplier : float option
  }

type provider_entry = Model_provider_catalog.entry =
  { id : string
  ; aliases : string list
  ; kind : Provider_kind.t
  ; identity_kinds : Provider_kind.t list
  ; base_url : string
  ; request_path : string
  ; requires_api_key : bool
  ; default_model : string option
  ; discovery_timeout_s : float option
  ; capability_policy : Model_provider_catalog.capability_policy
  ; supports_parallel_tool_suppression : bool
  ; supports_extended_cache_ttl : bool
  ; supports_prompt_cache_retention : bool
  ; cache_session_wire : Capability_vocab.cache_session_wire
  ; cache_session_header : string option
  ; supports_provider_routing_filter : bool
  ; default_cache_ttl_s : float option
  ; default_cache_retention : Capability_vocab.cache_retention option
  ; serves_bare_models : Model_identifiers.Model_id.t list
  }

module String_map = Map.Make (String)
module Row_key_map = Map.Make (Model_identifiers.Equality_key)

type t =
  { models : model_entry list
  ; providers : provider_entry list
  ; bare_rows : model_entry Row_key_map.t
    (* Provider-independent rows only. A hit does not grant a provider
       permission to serve that row. *)
  ; scoped_rows : model_entry Row_key_map.t String_map.t
    (* The rows that name a provider, by the provider's normalized label and
       then by the row's [Model_id.equality_key], each to the first such row
       in [models]: the row [lookup_for_provider] answers with, found
       without scanning [models]. A catalog is never changed after [make]. *)
  }

let normalize_label value = String.lowercase_ascii (String.trim value)

let index_rows models =
  List.fold_left
    (fun (bare, scoped) (entry : model_entry) ->
       let key = Model_identifiers.Model_id.equality_key entry.model_id in
       let add_first rows =
         if Row_key_map.mem key rows then rows else Row_key_map.add key entry rows
       in
       match entry.provider_name with
       | None -> add_first bare, scoped
       | Some declared ->
         let label = normalize_label declared in
         let rows =
           match String_map.find_opt label scoped with
           | Some rows -> rows
           | None -> Row_key_map.empty
         in
         bare, String_map.add label (add_first rows) scoped)
    (Row_key_map.empty, String_map.empty)
    models
;;

let make ~models ~providers =
  let bare_rows, scoped_rows = index_rows models in
  { models; providers; bare_rows; scoped_rows }
;;

let empty = make ~models:[] ~providers:[]
let model_entries t = t.models
let provider_entries t = t.providers
let without_providers t = { t with providers = [] }

let with_model_overrides catalog declarations =
  let entries = Capability_manifest.entries declarations in
  let overrides = List.fold_left (fun index (entry : Capability_manifest.entry) ->
    Row_key_map.add (Model_identifiers.Model_id.equality_key entry.model_id) entry index)
    Row_key_map.empty entries in
  let replace previous (entry : Capability_manifest.entry) : model_entry =
    { model_id = entry.model_id
    ; suggested_clients = (match previous with Some row -> row.suggested_clients | None -> [])
    ; suggested_client_efforts =
        (match previous with Some row -> row.suggested_client_efforts | None -> [])
    ; base_label = entry.base_label
    ; provider_name = None
    ; max_context_tokens = entry.max_context_tokens
    ; serving_constraint = (match previous with Some row -> row.serving_constraint | None -> None)
    ; max_output_tokens = entry.max_output_tokens
    ; supports_tools = entry.supports_tools
    ; supports_tool_choice = entry.supports_tool_choice
    ; supports_required_tool_choice = entry.supports_required_tool_choice
    ; supports_named_tool_choice = entry.supports_named_tool_choice
    ; supports_parallel_tool_calls = entry.supports_parallel_tool_calls
    ; supports_function_response_parts = entry.supports_function_response_parts
    ; assistant_tool_content_format = entry.assistant_tool_content_format
    ; chat_output_budget_field = entry.chat_output_budget_field
    ; responses_system_prompt_carrier = entry.responses_system_prompt_carrier
    ; tool_schema_conformance = entry.tool_schema_conformance
    ; supports_reasoning = entry.supports_reasoning
    ; emits_usage_tokens = entry.emits_usage_tokens
    ; accepted_reasoning_efforts = entry.accepted_reasoning_efforts
    ; supports_response_format_json = entry.supports_response_format_json
    ; supports_structured_output = entry.supports_structured_output
    ; json_schema_dialect = entry.json_schema_dialect
    ; supports_multimodal_inputs = entry.supports_multimodal_inputs
    ; supports_image_input = entry.supports_image_input
    ; supports_audio_input = entry.supports_audio_input
    ; supports_video_input = entry.supports_video_input
    ; supports_document_input = entry.supports_document_input
    ; modality_priority = entry.modality_priority
    ; image_output = entry.image_output
    ; task = (match previous with Some row -> row.task | None -> None)
    ; supported_models = entry.supported_models
    ; supports_native_streaming = entry.supports_native_streaming
    ; supports_system_prompt = entry.supports_system_prompt
    ; supports_assistant_prefill = entry.supports_assistant_prefill
    ; supports_prompt_caching = entry.supports_prompt_caching
    ; prompt_cache_wire = entry.prompt_cache_wire
    ; supports_explicit_cache_opt_out = entry.supports_explicit_cache_opt_out
    ; supports_deferred_tool_loading = entry.supports_deferred_tool_loading
    ; supports_top_k = entry.supports_top_k
    ; supports_min_p = entry.supports_min_p
    ; supports_seed = entry.supports_seed
    ; ignored_sampling_parameters = entry.ignored_sampling_parameters
    ; recommended_temperature =
        (match previous with Some row -> row.recommended_temperature | None -> None)
    ; thinking_control_format = entry.thinking_control_format
    ; anthropic_thinking_control = entry.anthropic_thinking_control
    ; preserve_thinking_control_format = entry.preserve_thinking_control_format
    ; content_inline_reasoning = entry.content_inline_reasoning
    ; reasoning_output_format = entry.reasoning_output_format
    ; reasoning_streaming_format = entry.reasoning_streaming_format
    ; reasoning_replay = entry.reasoning_replay
    ; input_per_million = (match previous with Some row -> row.input_per_million | None -> None)
    ; output_per_million = (match previous with Some row -> row.output_per_million | None -> None)
    ; long_context = (match previous with Some row -> row.long_context | None -> None)
    ; cache_write_multiplier = (match previous with Some row -> row.cache_write_multiplier | None -> None)
    ; cache_write_1h_multiplier = (match previous with Some row -> row.cache_write_1h_multiplier | None -> None)
    ; cache_write_12h_multiplier = (match previous with Some row -> row.cache_write_12h_multiplier | None -> None)
    ; cache_read_multiplier = (match previous with Some row -> row.cache_read_multiplier | None -> None)
    } in
  let seen, models = List.fold_left (fun (seen, models) (row : model_entry) ->
    match row.provider_name with
    | Some _ -> seen, row :: models
    | None ->
      let key = Model_identifiers.Model_id.equality_key row.model_id in
      match Row_key_map.find_opt key overrides with
      | None -> seen, row :: models
      | Some entry ->
        Row_key_map.add key () seen, replace (Some row) entry :: models)
    (Row_key_map.empty, []) catalog.models in
  let added = List.filter_map (fun (entry : Capability_manifest.entry) ->
    if Row_key_map.mem (Model_identifiers.Model_id.equality_key entry.model_id) seen
    then None else Some (replace None entry)) entries in
  make ~models:(List.rev_append models added) ~providers:catalog.providers
;;

let with_provider_entry t provider = { t with providers = [provider] }
;;

let find_string_field ~entry_id key toml =
  match Otoml.find_opt toml Otoml.get_string [ key ] with
  | Some s -> Ok (Some s)
  | None -> Ok None
  | exception Otoml.Type_error _ ->
    Error (Printf.sprintf "model entry %S field %S expected string" entry_id key)
;;

let non_empty_string_field ~entry_id key toml =
  match find_string_field ~entry_id key toml with
  | Error _ as error -> error
  | Ok None -> Ok None
  | Ok (Some raw) ->
    let trimmed = String.trim raw in
    if trimmed = ""
    then Error (Printf.sprintf "model entry %S field %S must not be empty" entry_id key)
    else if raw <> trimmed
    then
      Error
        (Printf.sprintf
           "model entry %S field %S must not have leading or trailing whitespace"
           entry_id
           key)
    else Ok (Some (String.lowercase_ascii raw))
;;

let canonical_string_opt ~entry_id key ~allowed toml =
  match find_string_field ~entry_id key toml with
  | Error _ as e -> e
  | Ok None -> Ok None
  | Ok (Some raw) ->
    let normalized = String.lowercase_ascii (String.trim raw) in
    if List.mem normalized allowed
    then Ok (Some raw)
    else
      Error
        (Printf.sprintf
           "model entry %S field %S has unknown value %S (canonical: %s)"
           entry_id
           key
           normalized
           (String.concat ", " allowed))
;;

let optional_field ~entry_id ~expected getter key toml =
  try Ok (Otoml.find_opt toml getter [ key ]) with
  | Otoml.Type_error _ ->
    Error (Printf.sprintf "model entry %S field %S expected %s" entry_id key expected)
;;

let bool_field ~entry_id = optional_field ~entry_id ~expected:"bool" Otoml.get_boolean
let int_field ~entry_id = optional_field ~entry_id ~expected:"integer" Otoml.get_integer
let float_field ~entry_id = optional_field ~entry_id ~expected:"float" Otoml.get_float

let string_list_field ~entry_id =
  optional_field ~entry_id ~expected:"string array" (Otoml.get_array Otoml.get_string)
;;

let exact_non_empty_string_list_opt ~entry_id key toml =
  match string_list_field ~entry_id key toml with
  | Error _ as error -> error
  | Ok None -> Ok None
  | Ok (Some []) ->
    Error
      (Printf.sprintf
         "model entry %S field %S must contain at least one value"
         entry_id
         key)
  | Ok (Some values) ->
    let rec validate seen = function
      | [] -> Ok (Some values)
      | raw :: rest ->
        let trimmed = String.trim raw in
        if trimmed = ""
        then
          Error
            (Printf.sprintf
               "model entry %S field %S values must not be empty"
               entry_id
               key)
        else if raw <> trimmed
        then
          Error
            (Printf.sprintf
               "model entry %S field %S values must not have leading or trailing \
                whitespace"
               entry_id
               key)
        else if List.mem raw seen
        then
          Error
            (Printf.sprintf
               "model entry %S field %S contains duplicate value %S"
               entry_id
               key
               raw)
        else validate (raw :: seen) rest
    in
    validate [] values
;;

let canonical_string_list_opt ~entry_id key ~allowed toml =
  match string_list_field ~entry_id key toml with
  | Error _ as error -> error
  | Ok None -> Ok None
  | Ok (Some values) ->
    let unknown =
      List.filter_map
        (fun raw ->
           let normalized = String.lowercase_ascii (String.trim raw) in
           if List.mem normalized allowed then None else Some normalized)
        values
    in
    (match unknown with
     | [] -> Ok (Some values)
     | values ->
       Error
         (Printf.sprintf
            "model entry %S field %S has unknown value(s) %s (canonical: %s)"
            entry_id
            key
            (String.concat ", " values)
            (String.concat ", " allowed)))
;;

let reasoning_streaming_format_opt ~entry_id key toml =
  match find_string_field ~entry_id key toml with
  | Error _ as e -> e
  | Ok None -> Ok None
  | Ok (Some raw) ->
    (match Capability_vocab.reasoning_streaming_format_of_string raw with
     | Some _ -> Ok (Some raw)
     | None ->
       let normalized = String.lowercase_ascii (String.trim raw) in
       Error
         (Printf.sprintf
            "model entry %S field %S has unknown value %S (canonical: %s)"
            entry_id
            key
            normalized
            Capability_vocab.reasoning_streaming_format_syntax))
;;

let sampling_parameters_opt ~entry_id key toml =
  match string_list_field ~entry_id key toml with
  | Error _ as error -> error
  | Ok None -> Ok None
  | Ok (Some values) ->
    let parsed_rev, unknown_rev =
      List.fold_left
        (fun (parsed, unknown) raw ->
           match Capability_vocab.sampling_parameter_of_string raw with
           | Some parameter -> parameter :: parsed, unknown
           | None -> parsed, String.lowercase_ascii (String.trim raw) :: unknown)
        ([], [])
        values
    in
    let parsed = List.rev parsed_rev
    and unknown = List.rev unknown_rev in
    (match unknown with
     | [] -> Ok (Some parsed)
     | values ->
       Error
         (Printf.sprintf
            "model entry %S field %S has unknown value(s) %s (canonical: %s)"
            entry_id
            key
            (String.concat ", " values)
            (String.concat ", " Capability_vocab.sampling_parameter_values)))
;;

(* Typed at the parse boundary: an entry either declares a canonical task or
   fails the whole catalog load. Storing the raw string here would defer the
   unknown-value decision to a warn-and-keep-base fallback at capability
   application time. *)
let task_opt ~entry_id key toml =
  match find_string_field ~entry_id key toml with
  | Error e -> Error e
  | Ok None -> Ok None
  | Ok (Some raw) ->
    (match Capability_vocab.task_of_string raw with
     | Some _ as task -> Ok task
     | None ->
       Error
         (Printf.sprintf
            "model entry %S field %S has unknown value %S (canonical: %s)"
            entry_id
            key
            (String.lowercase_ascii (String.trim raw))
            (String.concat ", " Capability_vocab.task_values)))
;;

let anthropic_thinking_control_opt ~entry_id key toml =
  match
    canonical_string_opt
      ~entry_id
      key
      ~allowed:Capability_vocab.anthropic_thinking_control_values
      toml
  with
  | Error _ as error -> error
  | Ok None -> Ok None
  | Ok (Some raw) ->
    (match Capability_vocab.anthropic_thinking_control_of_string raw with
     | Some control -> Ok (Some control)
     | None ->
       Error
         (Printf.sprintf
            "model entry %S field %S has unknown value %S (canonical: %s)"
            entry_id
            key
            (String.lowercase_ascii (String.trim raw))
            (String.concat ", " Capability_vocab.anthropic_thinking_control_values)))
;;

(* Every field [parse_entry] reads below. A misspelled or stale key (e.g.
   [suports_tools]) would otherwise be silently ignored, leaving the capability
   at its default and hiding the misconfiguration. Enumerate the table keys and
   fail closed on anything unknown, mirroring
   [Capability_manifest.reject_unknown_keys]. Keep this list in sync with the
   record construction below. *)
let known_entry_keys =
  [ "model_id"
  ; "suggested_clients"
  ; "suggested_client_efforts"
  ; "base"
  ; "provider_name"
  ; "max_context_tokens"
  ; "serving_constraint_source_kind"
  ; "serving_constraint_source"
  ; "serving_constraint_checked_at_unix_s"
  ; "serving_constraint_confidence"
  ; "serving_constraint_expires_at_unix_s"
  ; "serving_constraint_accepted_through_tokens"
  ; "serving_constraint_rejected_from_tokens"
  ; "max_output_tokens"
  ; "supports_tools"
  ; "supports_tool_choice"
  ; "supports_required_tool_choice"
  ; "supports_named_tool_choice"
  ; "supports_parallel_tool_calls"
  ; "supports_function_response_parts"
  ; "assistant_tool_content_format"
  ; "chat_output_budget_field"
  ; "responses_system_prompt_carrier"
  ; "tool_schema_conformance"
  ; "supports_reasoning"
  ; "emits_usage_tokens"
  ; "accepted_reasoning_efforts"
  ; "supports_response_format_json"
  ; "supports_structured_output"
  ; "json_schema_dialect"
  ; "supports_multimodal_inputs"
  ; "supports_image_input"
  ; "supports_audio_input"
  ; "supports_video_input"
  ; "supports_document_input"
  ; "modality_priority"
  ; "image_output"
  ; "task"
  ; "supported_models"
  ; "supports_native_streaming"
  ; "supports_system_prompt"
  ; "supports_assistant_prefill"
  ; "supports_prompt_caching"
  ; "prompt_cache_wire"
  ; "supports_explicit_cache_opt_out"
  ; "supports_deferred_tool_loading"
  ; "supports_top_k"
  ; "supports_min_p"
  ; "supports_seed"
  ; "ignored_sampling_parameters"
  ; "recommended_temperature"
  ; "thinking_control_format"
  ; "thinking_control_token"
  ; "anthropic_thinking_control"
  ; "preserve_thinking_control_format"
  ; "content_inline_reasoning"
  ; "reasoning_output_format"
  ; "reasoning_streaming_format"
  ; "reasoning_replay"
  ; "input_per_million"
  ; "output_per_million"
  ; "long_context_threshold_tokens"
  ; "long_input_per_million"
  ; "long_output_per_million"
  ; "cache_write_multiplier"
  ; "cache_write_1h_multiplier"
  ; "cache_write_12h_multiplier"
  ; "cache_read_multiplier"
  ]
;;

let reject_unknown_entry_keys ~entry_id entry_toml =
  match Otoml.list_table_keys_result entry_toml with
  | Error _ -> Ok () (* not a table; the model_id shape check already handled it *)
  | Ok keys ->
    (match List.filter (fun k -> not (List.mem k known_entry_keys)) keys with
     | [] -> Ok ()
     | unknown ->
       Error
         (Printf.sprintf
            "model entry %S contains unknown field(s): %s"
            entry_id
            (String.concat ", " unknown)))
;;

let parse_entry entry_toml =
  let* model_id =
    match find_string_field ~entry_id:"<unknown>" "model_id" entry_toml with
    | Error _ -> Error "model entry field \"model_id\" expected string"
    | Ok None -> Error "model entry missing required \"model_id\" field"
    | Ok (Some raw) ->
      let* model_id = Model_identifiers.Model_id.of_string raw in
      let* () =
        reject_unknown_entry_keys
          ~entry_id:(Model_identifiers.Model_id.to_string model_id)
          entry_toml
      in
      Ok model_id
  in
  let entry_id = Model_identifiers.Model_id.to_string model_id in
  let* suggested_clients =
    let* names = string_list_field ~entry_id "suggested_clients" entry_toml in
    let rec parse seen = function
      | [] -> Ok (List.rev seen)
      | name :: rest ->
        let* client = match name with
          | "claude_code" -> Ok Claude_code
          | "codex" -> Ok Codex
          | other -> Error (Printf.sprintf
              "model entry %S has unknown suggested client %S" entry_id other) in
        if List.mem client seen then
          Error (Printf.sprintf "model entry %S has duplicate suggested client %S" entry_id name)
        else parse (client :: seen) rest in
    parse [] (Option.value names ~default:[])
  in
  let* suggested_client_efforts =
    let* names = string_list_field ~entry_id "suggested_client_efforts" entry_toml in
    match names with
    | None -> Ok []
    | Some [] ->
      Error (Printf.sprintf "model entry %S field \"suggested_client_efforts\" must not be empty" entry_id)
    | Some (_ :: _) when suggested_clients = [] ->
      Error (Printf.sprintf "model entry %S declares \"suggested_client_efforts\" without \"suggested_clients\"" entry_id)
    | Some names ->
      let rec parse seen = function
        | [] -> Ok (List.rev seen)
        | name :: rest ->
          let* effort = match Reasoning_effort.of_string name with
            | Some effort when String.equal name (Reasoning_effort.to_string effort) -> Ok effort
            | Some _ | None ->
              Error (Printf.sprintf
                "model entry %S has unknown suggested client effort %S" entry_id name) in
          if List.mem effort seen then
            Error (Printf.sprintf "model entry %S has duplicate suggested client effort %S" entry_id name)
          else parse (effort :: seen) rest in
      parse [] names
  in
  let* base_label_raw =
    canonical_string_opt
      ~entry_id
      "base"
      ~allowed:Capability_vocab.base_label_values
      entry_toml
  in
  let* base_label = match base_label_raw with
    | None -> Ok None
    | Some raw ->
      (match Capability_preset.of_string raw with
       | Some preset -> Ok (Some preset)
       | None -> Error (Printf.sprintf "model entry %S has unknown base preset %S" entry_id raw)) in
  let* provider_name =
    non_empty_string_field ~entry_id "provider_name" entry_toml
  in
  let* max_context_tokens =
    int_field ~entry_id "max_context_tokens" entry_toml
  in
  let* serving_constraint =
    Serving_constraint_catalog.parse ~entry_id entry_toml
  in
  let* max_output_tokens = int_field ~entry_id "max_output_tokens" entry_toml in
  let* emits_usage_tokens = bool_field ~entry_id "emits_usage_tokens" entry_toml in
  let* supports_tools = bool_field ~entry_id "supports_tools" entry_toml in
  let* supports_tool_choice =
    bool_field ~entry_id "supports_tool_choice" entry_toml
  in
  let* supports_required_tool_choice =
    bool_field ~entry_id "supports_required_tool_choice" entry_toml
  in
  let* supports_named_tool_choice =
    bool_field ~entry_id "supports_named_tool_choice" entry_toml
  in
  let* supports_parallel_tool_calls =
    bool_field ~entry_id "supports_parallel_tool_calls" entry_toml
  in
  let* supports_function_response_parts =
    bool_field ~entry_id "supports_function_response_parts" entry_toml
  in
  let* assistant_tool_content_format =
    canonical_string_opt
      ~entry_id
      "assistant_tool_content_format"
      ~allowed:Capability_vocab.assistant_tool_content_format_values
      entry_toml
  in
  let* chat_output_budget_field =
    canonical_string_opt
      ~entry_id
      "chat_output_budget_field"
      ~allowed:Capability_vocab.chat_output_budget_field_values
      entry_toml
  in
  let* responses_system_prompt_carrier =
    canonical_string_opt
      ~entry_id
      "responses_system_prompt_carrier"
      ~allowed:Capability_vocab.responses_system_prompt_carrier_values
      entry_toml
  in
  let* tool_schema_conformance =
    canonical_string_opt
      ~entry_id
      "tool_schema_conformance"
      ~allowed:Capability_vocab.tool_schema_conformance_values
      entry_toml
  in
  let* json_schema_dialect =
    let* raw = canonical_string_opt ~entry_id "json_schema_dialect"
      ~allowed:Capability_vocab.json_schema_dialect_values entry_toml in
    match raw with
    | None -> Ok None
    | Some value ->
      (match Capability_vocab.json_schema_dialect_of_string value with
       | Some dialect -> Ok (Some dialect)
       | None -> Error ("invalid json_schema_dialect: " ^ value))
  in
  let* supports_reasoning =
    bool_field ~entry_id "supports_reasoning" entry_toml
  in
  let* accepted_reasoning_efforts =
    canonical_string_list_opt
      ~entry_id
      "accepted_reasoning_efforts"
      ~allowed:Reasoning_effort.all_wire_values
      entry_toml
  in
  let* supports_response_format_json =
    bool_field ~entry_id "supports_response_format_json" entry_toml
  in
  let* supports_structured_output =
    bool_field ~entry_id "supports_structured_output" entry_toml
  in
  let* supports_multimodal_inputs =
    bool_field ~entry_id "supports_multimodal_inputs" entry_toml
  in
  let* supports_image_input =
    bool_field ~entry_id "supports_image_input" entry_toml
  in
  let* supports_audio_input =
    bool_field ~entry_id "supports_audio_input" entry_toml
  in
  let* supports_video_input =
    bool_field ~entry_id "supports_video_input" entry_toml
  in
  let* supports_document_input =
    bool_field ~entry_id "supports_document_input" entry_toml
  in
  let* modality_priority =
    canonical_string_opt
      ~entry_id
      "modality_priority"
      ~allowed:Capability_vocab.modality_priority_values
      entry_toml
  in
  let* image_output =
    let* raw =
      canonical_string_opt
        ~entry_id
        "image_output"
        ~allowed:Capability_vocab.image_output_contract_values
        entry_toml
    in
    match raw with
    | None -> Ok None
    | Some value ->
      (match Capability_vocab.image_output_contract_of_string value with
       | Some contract -> Ok (Some contract)
       | None -> Error (Printf.sprintf "model entry %S has invalid image_output %S" entry_id value))
  in
  let* task = task_opt ~entry_id "task" entry_toml in
  let* supported_models =
    exact_non_empty_string_list_opt ~entry_id "supported_models" entry_toml
  in
  let* supports_native_streaming =
    bool_field ~entry_id "supports_native_streaming" entry_toml
  in
  let* supports_system_prompt =
    bool_field ~entry_id "supports_system_prompt" entry_toml
  in
  let* supports_assistant_prefill =
    bool_field ~entry_id "supports_assistant_prefill" entry_toml
  in
  let* supports_prompt_caching =
    bool_field ~entry_id "supports_prompt_caching" entry_toml
  in
  let* prompt_cache_wire =
    canonical_string_opt
      ~entry_id
      "prompt_cache_wire"
      ~allowed:Capability_vocab.prompt_cache_wire_values
      entry_toml
  in
  let* supports_explicit_cache_opt_out =
    bool_field ~entry_id "supports_explicit_cache_opt_out" entry_toml
  in
  let* supports_deferred_tool_loading =
    bool_field ~entry_id "supports_deferred_tool_loading" entry_toml
  in
  let* supports_top_k = bool_field ~entry_id "supports_top_k" entry_toml in
  let* supports_min_p = bool_field ~entry_id "supports_min_p" entry_toml in
  let* supports_seed = bool_field ~entry_id "supports_seed" entry_toml in
  let* ignored_sampling_parameters =
    sampling_parameters_opt ~entry_id "ignored_sampling_parameters" entry_toml
  in
  let* recommended_temperature =
    float_field ~entry_id "recommended_temperature" entry_toml
  in
  let* thinking_control_format_raw =
    find_string_field ~entry_id "thinking_control_format" entry_toml
  in
  let* thinking_control_token =
    find_string_field ~entry_id "thinking_control_token" entry_toml
  in
  let* thinking_control_format =
    Capability_vocab.decode_optional_thinking_control_format
      ~label:thinking_control_format_raw
      ~token:thinking_control_token
    |> Result.map_error (fun error ->
      Printf.sprintf
        "model entry %S %s"
        (Model_identifiers.Model_id.to_string model_id)
        (Capability_vocab.thinking_control_format_codec_error_to_string error))
  in
  let* anthropic_thinking_control =
    anthropic_thinking_control_opt
      ~entry_id
      "anthropic_thinking_control"
      entry_toml
  in
  let* preserve_thinking_control_format =
    canonical_string_opt
      ~entry_id
      "preserve_thinking_control_format"
      ~allowed:Capability_vocab.preserve_thinking_control_format_values
      entry_toml
  in
  let* content_inline_reasoning =
    canonical_string_opt
      ~entry_id
      "content_inline_reasoning"
      ~allowed:Capability_vocab.content_inline_reasoning_values
      entry_toml
  in
  let* reasoning_output_format =
    canonical_string_opt
      ~entry_id
      "reasoning_output_format"
      ~allowed:Capability_vocab.reasoning_output_format_values
      entry_toml
  in
  let* reasoning_streaming_format =
    reasoning_streaming_format_opt
      ~entry_id
      "reasoning_streaming_format"
      entry_toml
  in
  let* reasoning_replay =
    canonical_string_opt
      ~entry_id
      "reasoning_replay"
      ~allowed:Capability_vocab.reasoning_replay_values
      entry_toml
  in
  let* input_per_million =
    float_field ~entry_id "input_per_million" entry_toml
  in
  let* output_per_million =
    float_field ~entry_id "output_per_million" entry_toml
  in
  let* long_context_threshold_tokens =
    int_field ~entry_id "long_context_threshold_tokens" entry_toml
  in
  let* long_input_per_million =
    float_field ~entry_id "long_input_per_million" entry_toml
  in
  let* long_output_per_million =
    float_field ~entry_id "long_output_per_million" entry_toml
  in
  let* long_context =
    match long_context_threshold_tokens, long_input_per_million, long_output_per_million with
    | Some threshold_tokens, Some input_per_million, Some output_per_million ->
      Ok (Some { threshold_tokens; input_per_million; output_per_million })
    | None, None, None -> Ok None
    | Some _, _, _ | _, Some _, _ | _, _, Some _ ->
      Error (Printf.sprintf "model entry %S has incomplete long-context pricing" entry_id)
  in
  let* cache_write_multiplier =
    float_field ~entry_id "cache_write_multiplier" entry_toml
  in
  let* cache_write_1h_multiplier =
    float_field ~entry_id "cache_write_1h_multiplier" entry_toml
  in
  let* cache_write_12h_multiplier =
    float_field ~entry_id "cache_write_12h_multiplier" entry_toml
  in
  let* cache_read_multiplier =
    float_field ~entry_id "cache_read_multiplier" entry_toml
  in
  Ok
    { model_id
    ; suggested_clients
    ; suggested_client_efforts
    ; base_label
    ; provider_name
    ; max_context_tokens
    ; serving_constraint
    ; max_output_tokens
    ; supports_tools
    ; supports_tool_choice
    ; supports_required_tool_choice
    ; supports_named_tool_choice
    ; supports_parallel_tool_calls
    ; supports_function_response_parts
    ; assistant_tool_content_format
    ; chat_output_budget_field
    ; responses_system_prompt_carrier
    ; tool_schema_conformance
    ; supports_reasoning
    ; emits_usage_tokens
    ; accepted_reasoning_efforts
    ; supports_response_format_json
    ; supports_structured_output
    ; json_schema_dialect
    ; supports_multimodal_inputs
    ; supports_image_input
    ; supports_audio_input
    ; supports_video_input
    ; supports_document_input
    ; modality_priority
    ; image_output
    ; task
    ; supported_models
    ; supports_native_streaming
    ; supports_system_prompt
    ; supports_assistant_prefill
    ; supports_prompt_caching
    ; prompt_cache_wire
    ; supports_explicit_cache_opt_out
    ; supports_deferred_tool_loading
    ; supports_top_k
    ; supports_min_p
    ; supports_seed
    ; ignored_sampling_parameters
    ; recommended_temperature
    ; thinking_control_format
    ; anthropic_thinking_control
    ; preserve_thinking_control_format
    ; content_inline_reasoning
    ; reasoning_output_format
    ; reasoning_streaming_format
    ; reasoning_replay
    ; input_per_million
    ; output_per_million
    ; long_context
    ; cache_write_multiplier
    ; cache_write_1h_multiplier
    ; cache_write_12h_multiplier
    ; cache_read_multiplier
    }
;;

let%test "parse_entry rejects an unknown/misspelled field, not silently dropped" =
  (* A typo like [suports_tools] must fail closed rather than leave
     supports_tools at its default with no signal (Agent Core contract silent-swallow). *)
  let entry = Otoml.Parser.from_string "model_id = \"m\"\nsuports_tools = true" in
  match parse_entry entry with
  | Error _ -> true
  | Ok _ -> false
;;

let%test "parse_entry accepts an entry whose fields are all known" =
  let entry = Otoml.Parser.from_string "model_id = \"m\"\nsupports_tools = true" in
  match parse_entry entry with
  | Ok _ -> true
  | Error _ -> false
;;

let%test "parse_entry rejects empty supported_models list" =
  let entry = Otoml.Parser.from_string "model_id = \"m\"\nsupported_models = []" in
  match parse_entry entry with
  | Error _ -> true
  | Ok _ -> false
;;

let%test "parse_entry rejects whitespace-only supported_models item" =
  let entry =
    Otoml.Parser.from_string "model_id = \"m\"\nsupported_models = [\"   \"]"
  in
  match parse_entry entry with
  | Error _ -> true
  | Ok _ -> false
;;

let%test "parse_entry rejects duplicate supported_models" =
  let entry =
    Otoml.Parser.from_string
      "model_id = \"m\"\nsupported_models = [\"model-a\", \"model-a\"]"
  in
  match parse_entry entry with
  | Error _ -> true
  | Ok _ -> false
;;

let%test "parse_entry parses a canonical task value into the closed variant" =
  let entry = Otoml.Parser.from_string "model_id = \"m\"\ntask = \"transcription\"" in
  match parse_entry entry with
  | Ok { task; _ } -> task = Some Capability_vocab.Transcription
  | Error _ -> false
;;

let%test "parse_entry rejects an unknown task value, not silently dropped" =
  let entry = Otoml.Parser.from_string "model_id = \"m\"\ntask = \"chat\"" in
  match parse_entry entry with
  | Error _ -> true
  | Ok _ -> false
;;

let%test "parse_entry leaves task undeclared as None" =
  let entry = Otoml.Parser.from_string "model_id = \"m\"" in
  match parse_entry entry with
  | Ok { task = None; _ } -> true
  | Ok _ | Error _ -> false
;;

let%test "parse_entry parses Anthropic thinking control as typed catalog data" =
  let entry =
    Otoml.Parser.from_string
      "model_id = \"thinking-control-parse-fixture\"\n\
       anthropic_thinking_control = \"adaptive_default\""
  in
  match parse_entry entry with
  | Ok { anthropic_thinking_control; _ } ->
    anthropic_thinking_control = Some Capability_vocab.Adaptive_default
  | Error _ -> false
;;

let%test "parse_entry rejects unknown Anthropic thinking control" =
  List.for_all
    (fun policy ->
       let entry =
         Otoml.Parser.from_string
           (Printf.sprintf
              "model_id = \"m\"\nanthropic_thinking_control = %S"
              policy)
       in
       Result.is_error (parse_entry entry))
    [ "guessing"; "adaptive_only"; "adaptive_preferred" ]
;;

let%test "parse_entry parses ignored_sampling_parameters into closed variants" =
  let entry =
    Otoml.Parser.from_string
      "model_id = \"m\"\nignored_sampling_parameters = [\"temperature\", \"top_p\"]"
  in
  match parse_entry entry with
  | Ok { ignored_sampling_parameters; _ } ->
    ignored_sampling_parameters
    = Some [ Capability_vocab.Temperature; Capability_vocab.Top_p ]
  | Error _ -> false
;;

let%test "parse_entry rejects unknown ignored_sampling_parameters" =
  let entry =
    Otoml.Parser.from_string "model_id = \"m\"\nignored_sampling_parameters = [\"temp\"]"
  in
  match parse_entry entry with
  | Error _ -> true
  | Ok _ -> false
;;

let%test "parse_entry rejects an unknown base preset, not silent default" =
  (* An unknown [base] must fail closed here rather than resolve to
     [default_capabilities] downstream (Agent Core contract §2 rule 4). *)
  let entry = Otoml.Parser.from_string "model_id = \"m\"\nbase = \"not_a_preset\"" in
  match parse_entry entry with
  | Error _ -> true
  | Ok _ -> false
;;

let%test "parse_entry accepts a known base preset" =
  let entry = Otoml.Parser.from_string "model_id = \"m\"\nbase = \"openai_chat\"" in
  match parse_entry entry with
  | Ok _ -> true
  | Error _ -> false
;;

let parse_table_array toml key parse =
  match
    try Ok (Otoml.find_opt toml (Otoml.get_array Fun.id) [ key ]) with
    | Otoml.Type_error msg ->
      Error (Printf.sprintf "model catalog field %S must be an array: %s" key msg)
  with
  | Error _ as err -> err
  | Ok None -> Ok []
  | Ok (Some items) ->
    let results = List.map parse items in
    let errors =
      List.filter_map
        (function
          | Error e -> Some e
          | Ok _ -> None)
        results
    in
    if errors <> []
    then Error (String.concat "; " errors)
    else
      Ok
        (List.filter_map
           (function
             | Ok entry -> Some entry
             | Error _ -> None)
           results)
;;

(* The id is folded by the key the provider-scoped index files rows under,
   so no two rows this check lets through share an index slot. *)
let model_row_key (entry : model_entry) =
  Option.map normalize_label entry.provider_name,
  Model_identifiers.Model_id.equality_key entry.model_id
;;

let provider_entry_key (entry : provider_entry) = normalize_label entry.id

(* Two rows under one key make the winner a property of declaration order.
   They can disagree on any capability or price, so the catalog rejects the
   contradiction instead of silently choosing one. *)
let duplicate_model_label (entry : model_entry) =
  match entry.provider_name with
  | None ->
    Printf.sprintf
      "model row %S"
      (Model_identifiers.Model_id.to_string entry.model_id)
  | Some provider ->
    Printf.sprintf
      "model row %S for provider %S"
      (Model_identifiers.Model_id.to_string entry.model_id)
      provider
;;

let reject_duplicate_rows models providers =
  let rec first_dup seen = function
    | [] -> None
    | (key, label) :: rest ->
      if List.mem key seen then Some label else first_dup (key :: seen) rest
  in
  match
    first_dup [] (List.map (fun e -> model_row_key e, duplicate_model_label e) models)
  with
  | Some label -> Error (Printf.sprintf "model catalog declares %s twice" label)
  | None ->
    (match
       first_dup
         []
         (List.map
            (fun (e : provider_entry) ->
               provider_entry_key e, Printf.sprintf "provider row %S" e.id)
            providers)
     with
     | Some label -> Error (Printf.sprintf "model catalog declares %s twice" label)
     | None -> Ok ())
;;

let catalog_of_toml toml =
  match parse_table_array toml "models" parse_entry with
  | Error _ as e -> e
  | Ok models ->
    (match parse_table_array toml "providers" Model_provider_catalog.parse_entry with
     | Error _ as e -> e
     | Ok providers ->
       (match reject_duplicate_rows models providers with
        | Error _ as e -> e
        | Ok () -> Ok (make ~models ~providers)))
;;

let parse_catalog ~source parse =
  try
    let toml = parse () in
    catalog_of_toml toml
  with
  | Sys_error msg ->
    Error (Printf.sprintf "cannot read model catalog %s: %s" source msg)
  | Otoml.Parse_error (_pos, msg) ->
    Error (Printf.sprintf "model catalog TOML parse error in %s: %s" source msg)
  | Otoml.Type_error msg ->
    Error (Printf.sprintf "model catalog TOML type error in %s: %s" source msg)
;;

let of_toml_string ~source contents =
  parse_catalog ~source (fun () -> Otoml.Parser.from_string contents)
;;

let load_file path = parse_catalog ~source:path (fun () -> Otoml.Parser.from_file path)

(* The embedded bytes and both indexes are immutable for the life of the
   binary. Share parsing across direct callers and Catalog_snapshot. A file
   read and a user publication still have their own lifetimes. *)
let embedded =
  Lazy.Mutexed.from_fun (fun () ->
    of_toml_string ~source:"embedded default model catalog" Model_catalog_embedded.contents)
;;

let load_default () = Lazy.Mutexed.force embedded

let lookup t model_id =
  Row_key_map.find_opt (Model_identifiers.Model_id.equality_key model_id) t.bare_rows
;;

type provider_reference =
  | Declared_provider of string
  | Anonymous_wire of Provider_kind.t

let provider_entry_for_reference t = function
  | Anonymous_wire _ -> None
  | Declared_provider provider_name ->
    let requested = normalize_label provider_name in
    List.find_opt
      (fun (entry : provider_entry) ->
         String.equal requested (normalize_label entry.id)
         || List.exists
              (fun alias -> String.equal requested (normalize_label alias))
              entry.aliases)
      t.providers
;;

let lookup_scoped t ~provider key =
  let find_exact label =
    match String_map.find_opt label t.scoped_rows with
    | Some rows -> Row_key_map.find_opt key rows
    | None -> None
  in
  let requested = normalize_label (match provider with
    | Declared_provider id -> id
    | Anonymous_wire kind -> Provider_kind.to_string kind) in
  match find_exact requested with
  | Some _ as hit -> hit
  | None ->
    (match provider_entry_for_reference t provider with
     | Some entry ->
       let canonical = normalize_label entry.id in
       if String.equal canonical requested then None else find_exact canonical
     | None -> None)
;;

let lookup_for_provider_reference t ~provider ~model_id =
  lookup_scoped t ~provider (Model_identifiers.Model_id.equality_key model_id)
;;

let serves_bare_row t provider (row : model_entry) =
  match row.provider_name with
  | Some _ -> false
  | None ->
    (match provider with
     | Declared_provider _ ->
       (match provider_entry_for_reference t provider with
        | Some entry -> List.exists (fun family ->
            Model_identifiers.Model_id.equal family row.model_id)
            entry.serves_bare_models
        | None -> false)
     | Anonymous_wire Provider_kind.OpenAI_compat -> false
     | Anonymous_wire (Provider_kind.Anthropic | Kimi | Ollama | Gemini | Glm) -> true)
;;

let lookup_model_for_provider t ~provider ~model_id =
  let key = Model_identifiers.Model_id.equality_key model_id in
  match lookup_scoped t ~provider key with
  | Some _ as entry -> entry
  | None ->
    (match Row_key_map.find_opt key t.bare_rows with
     | Some row when serves_bare_row t provider row -> Some row
     | Some _ | None -> None)
;;

let lookup_model_for_provider_entry t ~(provider : provider_entry) ~model_id =
  let selected = with_provider_entry t provider in
  lookup_model_for_provider selected ~provider:(Declared_provider provider.id) ~model_id
;;

let model_entries_for_provider t ~provider =
  let model_entries = t.models in
  let requested = normalize_label (match provider with
    | Declared_provider id -> id
    | Anonymous_wire kind -> Provider_kind.to_string kind) in
  let scoped label = List.filter (fun (entry : model_entry) ->
    match entry.provider_name with
    | Some name -> String.equal (normalize_label name) label
    | None -> false) model_entries in
  let canonical = match provider_entry_for_reference t provider with
    | Some entry when not (String.equal (normalize_label entry.id) requested) ->
      scoped (normalize_label entry.id)
    | Some _ | None -> [] in
  let bare = List.filter (serves_bare_row t provider) model_entries in
  let _, reversed = List.fold_left (fun (seen, rows) (entry : model_entry) ->
    let key = Model_identifiers.Model_id.equality_key entry.model_id in
    if Row_key_map.mem key seen then seen, rows
    else Row_key_map.add key entry seen, entry :: rows)
    (Row_key_map.empty, []) (scoped requested @ canonical @ bare) in
  List.rev reversed
;;

(* Label-only readers do not possess declaration authority. Preserve their
   wire-label protection; capability callers carry the typed reference above. *)
let lookup_for_provider t ~provider_name ~model_id =
  let provider =
    match Provider_kind.of_canonical_string (normalize_label provider_name) with
    | Some kind -> Anonymous_wire kind
    | None -> Declared_provider provider_name in
  lookup_for_provider_reference t ~provider ~model_id
;;

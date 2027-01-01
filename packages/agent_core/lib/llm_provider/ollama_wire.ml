(* See ollama_wire.mli for module rationale. *)

open Types

type generation_state = Generating | Finished

let generation_state fields =
  let rec read seen = function
    | [] -> Option.to_result ~none:"malformed_ollama_response:missing_done" seen
    | ("done", `Bool value) :: rest ->
        (match seen with
         | None -> read (Some (if value then Finished else Generating)) rest
         | Some _ -> Error "malformed_ollama_response:duplicate_done")
    | ("done", _) :: _ -> Error "malformed_ollama_response:done_not_boolean"
    | _ :: rest -> read seen rest
  in
  read None fields
;;

type ollama_tool_call_delta =
  { oll_tc_index : int
  ; oll_tc_id : string option
  ; oll_tc_name : string option
  ; oll_tc_arguments : Openai_wire.tool_call_arguments option
  }

type ollama_chunk =
  { oll_model : string
  ; oll_delta_content : string option
  ; oll_delta_thinking : string option
  ; oll_tool_calls : ollama_tool_call_delta list
  ; oll_done_reason : string option
  ; oll_is_done : bool
  ; oll_usage : api_usage option
  ; oll_timings : inference_timings option
  }

type ollama_ndjson_parse_result =
  | Ollama_chunk of ollama_chunk
  | Ollama_provider_error of
      { message : string
      ; error_type : string option
      ; raw : string
      }
  | Ollama_parse_failed of
      { reason : string
      ; raw : string
      }

type kv_cache_semantics =
  | Exclusive_from_prompt_eval
  | Inclusive_in_prompt_eval

type kv_cache_read =
  { tokens : int
  ; semantics : kv_cache_semantics
  }

module Timing = Provider_http_codec.Timing

let cache_tokens = function
  | Timing.Inclusive tokens | Exclusive tokens when tokens >= 0 -> Some tokens
  | No_cache_field | Invalid_inclusive | Invalid_exclusive | Invalid_cache
  | Inclusive _ | Exclusive _ -> None
;;

let resolve_prompt_tokens ~prompt_eval_count ~kv_cache_read =
  let cache =
    match kv_cache_read with
    | None -> Timing.No_cache_field
    | Some { tokens; semantics = Exclusive_from_prompt_eval } -> Timing.Exclusive tokens
    | Some { tokens; semantics = Inclusive_in_prompt_eval } -> Timing.Inclusive tokens
  in
  let total, _ = Timing.ollama_prompt ~prompt_eval_count:(Some prompt_eval_count) ~cache in
  let read = cache_tokens cache in
  Option.value total ~default:0, Option.value read ~default:0, read
;;

let measurements ~counts ~cache json =
  let { Timing.evaluated = prompt_eval_count; decoded = predicted_n; invalid_count } =
    Option.value counts ~default:{ Timing.evaluated = None; decoded = None; invalid_count = false }
  in
  let input, prompt_n = Timing.ollama_prompt ~prompt_eval_count ~cache in
  let cache_n = cache_tokens cache in
  let output_tokens = Option.value ~default:0 predicted_n in
  let usage =
    match input, cache with
    | None, (Timing.Inclusive _ | Exclusive _ | Invalid_inclusive | Invalid_exclusive | Invalid_cache) -> None
    | (Some _, _ | None, No_cache_field) ->
      let input_tokens = Option.value ~default:0 input in
      if invalid_count || (input_tokens = 0 && output_tokens = 0) then None
      else Some { input_tokens; output_tokens; cache_creation_input_tokens = 0;
                  cache_read_input_tokens = Option.value cache_n ~default:0; cost_usd = None }
  in
  let prompt_ms = Provider_http_codec.Timing.ollama_ms json "prompt_eval_duration" in
  let predicted_ms = Provider_http_codec.Timing.ollama_ms json "eval_duration" in
  let timings =
    match prompt_n, prompt_ms, predicted_n, predicted_ms, cache_n with
    | None, None, None, None, None -> None
    | _ ->
      Some { prompt_n; prompt_ms; prompt_per_second = Types.tokens_per_second ~tokens:prompt_n ~ms:prompt_ms
           ; predicted_n; predicted_ms; predicted_per_second = Types.tokens_per_second ~tokens:predicted_n ~ms:predicted_ms
           ; cache_n } in
  usage, timings
;;

let response_measurements json =
  measurements ~counts:(Timing.ollama_counts json) ~cache:(Timing.ollama_cache json) json
;;

let ollama_required_fields json =
  let open Yojson.Safe.Util in
  match json with
  | `Assoc fields ->
      (match json |> member "model" |> to_string_option, generation_state fields with
       | Some model, Ok phase when not (Api_common.string_is_blank model) -> Some (model, phase = Finished)
       | (Some _ | None), (Ok _ | Error _) -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

type ollama_line_shape =
  | Ollama_data_fields of string * bool
  | Ollama_provider_error_fields of
      { message : string
      ; error_type : string option
      }
  | Ollama_malformed_fields of string

let ollama_line_shape json =
  let open Yojson.Safe.Util in
  match json |> member "error" with
  | `String message -> Ollama_provider_error_fields { message; error_type = None }
  | `Assoc error_fields ->
    let error = `Assoc error_fields in
    let message =
      error |> member "message" |> to_string_option |> Option.value ~default:""
    in
    let error_type = error |> member "type" |> to_string_option in
    Ollama_provider_error_fields { message; error_type }
  | `Null ->
    (match ollama_required_fields json with
     | Some (model, is_done) -> Ollama_data_fields (model, is_done)
     | None -> Ollama_malformed_fields "ollama_ndjson_missing_required_field")
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ ->
    Ollama_malformed_fields "ollama_ndjson_error_field_type"
;;

let parse_ollama_ndjson_chunk ?on_model_json ?on_usage data_str : ollama_ndjson_parse_result =
  let open Yojson.Safe.Util in
  try
    let json = Json_util.from_string_bounded_exn data_str in
    match ollama_line_shape json with
    | Ollama_provider_error_fields { message; error_type } ->
      Ollama_provider_error { message; error_type; raw = data_str }
    | Ollama_malformed_fields reason -> Ollama_parse_failed { reason; raw = data_str }
    | Ollama_data_fields (oll_model, oll_is_done) ->
      Option.iter (fun observe -> observe json) on_model_json;
      let oll_done_reason = json |> member "done_reason" |> to_string_option in
      let message = json |> member "message" in
      let oll_delta_content =
        match message with
        | `Assoc _ ->
          let s = message |> member "content" |> to_string_option in
          (match s with
           | Some "" -> None
           | other -> other)
        | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
      in
      let oll_delta_thinking =
        match message with
        | `Assoc _ ->
          let s = message |> member "thinking" |> to_string_option in
          (match s with
           | Some "" -> None
           | other -> other)
        | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
      in
      let oll_tool_calls =
        match message with
        | `Assoc _ ->
          (match message |> member "tool_calls" with
           | `List items ->
             List.mapi
               (fun idx tc ->
                  let func = tc |> member "function" in
                  let oll_tc_name = func |> member "name" |> to_string_option in
                  let oll_tc_id = tc |> member "id" |> to_string_option in
                  let oll_tc_arguments =
                    match func |> member "arguments" with
                    | `Null -> None
                    | (`Assoc _ | `List _) as v ->
                      Some (Openai_wire.Args_complete (Yojson.Safe.to_string v))
                    | `String s -> Some (Openai_wire.Args_fragment s)
                    | other -> Some (Openai_wire.Args_complete (Yojson.Safe.to_string other))
                  in
                  { oll_tc_index = idx; oll_tc_id; oll_tc_name; oll_tc_arguments })
               items
           | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ -> [])
        | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> []
      in
      let counts = Provider_http_codec.Timing.ollama_counts json in
      let cache = Provider_http_codec.Timing.ollama_cache json in
      let oll_usage, oll_timings = measurements ~counts ~cache json in
      let cache_read = Option.bind oll_timings (fun t -> t.cache_n) in
      if Option.is_some counts || cache <> Provider_http_codec.Timing.No_cache_field then
        Option.iter (fun observe -> observe json ~usage:oll_usage ~cache_read) on_usage;
      Ollama_chunk
        { oll_model
        ; oll_delta_content
        ; oll_delta_thinking
        ; oll_tool_calls
        ; oll_done_reason
        ; oll_is_done
        ; oll_usage
        ; oll_timings
        }
  with
  | Yojson.Json_error message ->
    Ollama_parse_failed { reason = "json_error: " ^ message; raw = data_str }
  | Type_error (message, _) ->
    Ollama_parse_failed { reason = "type_error: " ^ message; raw = data_str }
;;

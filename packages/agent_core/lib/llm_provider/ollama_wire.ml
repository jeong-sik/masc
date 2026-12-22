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

let non_negative_int_of_float f =
  if not (Float.is_finite f)
  then None
  else if f <= 0.0
  then Some 0
  else if f >= Float.of_int Int.max_int
  then Some Int.max_int
  else Some (int_of_float f)
;;

let strict_non_negative_int_of_json = function
  | `Int n when n >= 0 -> Some n
  | `Int _ -> None
  | `Intlit s ->
    (match int_of_string_opt s with
     | Some n when n >= 0 -> Some n
     | Some _ -> None
     | None ->
       (match float_of_string_opt s with
        | Some f when Float.is_finite f && f >= 0.0 -> non_negative_int_of_float f
        | Some _ | None -> None))
  | `Float f when Float.is_finite f && f >= 0.0 && Float.equal (Float.trunc f) f ->
    non_negative_int_of_float f
  | `Float _ | `Null | `Bool _ | `String _ | `List _ | `Assoc _ -> None
;;

let clamped_non_negative_int_of_json = function
  | `Int n -> Some (Json_util.clamp_non_negative n)
  | `Intlit s ->
    (match int_of_string_opt s with
     | Some n -> Some (Json_util.clamp_non_negative n)
     | None ->
       (match float_of_string_opt s with
        | Some f -> non_negative_int_of_float f
        | None -> None))
  | `Float f -> non_negative_int_of_float f
  | `Null | `Bool _ | `String _ | `List _ | `Assoc _ -> None
;;

let optional_non_negative_int_member key obj =
  Option.bind (Json_util.assoc_member_opt key obj) clamped_non_negative_int_of_json
;;

let non_negative_int_member key obj =
  Option.bind (Json_util.assoc_member_opt key obj) strict_non_negative_int_of_json
;;

let extract_kv_cache_read json =
  match json with
  | `Assoc _ ->
    let open Yojson.Safe.Util in
    (match non_negative_int_member "prompt_eval_cached_count" json with
     | Some tokens -> Some { tokens; semantics = Inclusive_in_prompt_eval }
     | None ->
       (match non_negative_int_member "cache_n" json with
        | Some tokens -> Some { tokens; semantics = Exclusive_from_prompt_eval }
        | None ->
          (match json |> member "timings" with
           | `Assoc _ as timings ->
             (match non_negative_int_member "cache_n" timings with
              | Some tokens -> Some { tokens; semantics = Exclusive_from_prompt_eval }
              | None -> None)
           | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None)
          |> function
          | Some _ as hit -> hit
          | None ->
            let inclusive =
              match json |> member "prompt_tokens_details" with
              | `Assoc _ as details -> non_negative_int_member "cached_tokens" details
              | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
                None
            in
            let inclusive =
              match inclusive with
              | Some _ as hit -> hit
              | None -> non_negative_int_member "cached_tokens" json
            in
            Option.map (fun tokens -> { tokens; semantics = Inclusive_in_prompt_eval }) inclusive))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

let resolve_prompt_tokens ~prompt_eval_count ~kv_cache_read =
  let prompt_eval_count = Json_util.clamp_non_negative prompt_eval_count in
  match kv_cache_read with
  | None -> prompt_eval_count, 0, None
  | Some { tokens; semantics = Exclusive_from_prompt_eval } ->
    let tokens = Json_util.clamp_non_negative tokens in
    Json_util.saturating_add_non_negative prompt_eval_count tokens, tokens, Some tokens
  | Some { tokens; semantics = Inclusive_in_prompt_eval } ->
    let tokens = Json_util.clamp_non_negative tokens in
    max prompt_eval_count tokens, tokens, Some tokens
;;

let response_measurements json =
  let prompt_count = optional_non_negative_int_member "prompt_eval_count" json in
  let predicted_n = optional_non_negative_int_member "eval_count" json in
  let cache = extract_kv_cache_read json in
  let input_tokens, cache_read_input_tokens, cache_n =
    resolve_prompt_tokens ~prompt_eval_count:(Option.value ~default:0 prompt_count)
      ~kv_cache_read:cache in
  let output_tokens = Option.value ~default:0 predicted_n in
  let usage =
    if input_tokens = 0 && output_tokens = 0 then None
    else Some { input_tokens; output_tokens; cache_creation_input_tokens = 0;
                cache_read_input_tokens; cost_usd = None } in
  (* The native duration measures newly evaluated tokens. Compatible engines
     reporting an exclusive prompt count have already removed the cache hits. *)
  let prompt_n =
    match cache with
    | Some { tokens; semantics = Inclusive_in_prompt_eval } ->
      Option.map (fun total -> max 0 (total - tokens)) prompt_count
    | Some { semantics = Exclusive_from_prompt_eval; _ } | None -> prompt_count in
  let prompt_ns = optional_non_negative_int_member "prompt_eval_duration" json in
  let predicted_ns = optional_non_negative_int_member "eval_duration" json in
  let ms = Option.map (fun ns -> float_of_int ns /. 1e6) in
  let per_second count duration =
    match count, duration with
    | Some n, Some ns when ns > 0 -> Some (float_of_int n /. (float_of_int ns /. 1e9))
    | Some _, Some _ | Some _, None | None, _ -> None in
  let timings =
    match prompt_n, prompt_ns, predicted_n, predicted_ns, cache_n with
    | None, None, None, None, None -> None
    | _ ->
      Some { prompt_n; prompt_ms = ms prompt_ns; prompt_per_second = per_second prompt_n prompt_ns;
             predicted_n; predicted_ms = ms predicted_ns; predicted_per_second = per_second predicted_n predicted_ns;
             cache_n } in
  usage, timings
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
      let oll_usage, oll_timings = response_measurements json in
      (* A zero reading has no compatibility usage. The presence of the
         wire counters distinguishes it from a timing-only frame. *)
      (match on_usage, oll_usage, oll_timings with
       | None, _, _
       | Some _, None, (None | Some { prompt_n = None; predicted_n = None; cache_n = None; _ }) -> ()
       | Some observe, usage, timings ->
         observe json ~usage ~cache_read:(Option.bind timings (fun t -> t.cache_n)));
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

[@@@coverage off]
(* ── parse_ollama_ndjson_chunk tests ──────────────────────── *)

let%test "parse_ollama_ndjson_chunk: content delta line" =
  let line =
    {|{"model":"qwen3:8b","message":{"role":"assistant","content":"hi"},"done":false}|}
  in
  match parse_ollama_ndjson_chunk line with
  | Ollama_parse_failed _ | Ollama_provider_error _ -> false
  | Ollama_chunk c ->
    c.oll_model = "qwen3:8b"
    && c.oll_delta_content = Some "hi"
    && c.oll_delta_thinking = None
    && c.oll_tool_calls = []
    && (not c.oll_is_done)
    && c.oll_usage = None
    && c.oll_timings = None
;;

let%test "parse_ollama_ndjson_chunk: done line carries timings + usage" =
  let line =
    {|{"model":"qwen3:8b","message":{"role":"assistant","content":""},
       "done_reason":"stop","done":true,
       "prompt_eval_count":15,"prompt_eval_duration":300000000,
       "eval_count":50,"eval_duration":1000000000}|}
  in
  match parse_ollama_ndjson_chunk line with
  | Ollama_parse_failed _ | Ollama_provider_error _ -> false
  | Ollama_chunk c ->
    c.oll_is_done
    && c.oll_done_reason = Some "stop"
    && (match c.oll_usage with
        | Some u -> u.input_tokens = 15 && u.output_tokens = 50
        | None -> false)
    &&
      (match c.oll_timings with
      | Some t ->
        t.predicted_n = Some 50
        && t.prompt_n = Some 15
        && (match t.predicted_per_second with
            | Some v -> abs_float (v -. 50.0) < 0.001
            | None -> false)
        &&
          (match t.prompt_per_second with
          | Some v -> abs_float (v -. 50.0) < 0.001
          | None -> false)
      | None -> false)
;;

let%test "parse_ollama_ndjson_chunk: zero eval_duration → per_second None" =
  let line =
    {|{"model":"qwen3:8b","message":{"role":"assistant","content":""},
       "done":true,"eval_count":10,"eval_duration":0}|}
  in
  match parse_ollama_ndjson_chunk line with
  | Ollama_chunk c ->
    (match c.oll_timings with
     | Some t -> t.predicted_n = Some 10 && t.predicted_per_second = None
     | None -> false)
  | Ollama_parse_failed _ | Ollama_provider_error _ -> false
;;

let%test "parse_ollama_ndjson_chunk: tool_calls fully formed in done line" =
  let line =
    {|{"model":"qwen3:8b","message":{"role":"assistant","content":"",
       "tool_calls":[{"function":{"name":"foo","arguments":{"x":1}}}]},
       "done":true,"done_reason":"tool_calls"}|}
  in
  match parse_ollama_ndjson_chunk line with
  | Ollama_parse_failed _ | Ollama_provider_error _ -> false
  | Ollama_chunk c ->
    (match c.oll_tool_calls with
     | [ tc ] ->
       tc.oll_tc_name = Some "foo"
       &&
         (match tc.oll_tc_arguments with
         | Some (Openai_wire.Args_fragment args | Openai_wire.Args_complete args) ->
           let json = Yojson.Safe.from_string args in
           json |> Yojson.Safe.Util.member "x" |> Yojson.Safe.Util.to_int = 1
         | None -> false)
     | unexpected_tool_calls ->
       let (_ : ollama_tool_call_delta list) = unexpected_tool_calls in
       false)
;;

let%test "parse_ollama_ndjson_chunk: malformed json is explicit" =
  match parse_ollama_ndjson_chunk "{not valid" with
  | Ollama_parse_failed _ -> true
  | Ollama_chunk _ | Ollama_provider_error _ -> false
;;

let%test "parse_ollama_ndjson_chunk: provider error is explicit" =
  match parse_ollama_ndjson_chunk {|{"error":"model failed"}|} with
  | Ollama_provider_error { message; error_type = None; raw } ->
    message = "model failed" && raw = {|{"error":"model failed"}|}
  | Ollama_chunk _ | Ollama_parse_failed _ -> false
  | Ollama_provider_error { error_type = Some _; _ } -> false
;;

let%test "parse_ollama_ndjson_chunk: missing provider message does not copy raw" =
  let raw = {|{"error":{"type":"server_error","detail":"opaque"}}|} in
  match parse_ollama_ndjson_chunk raw with
  | Ollama_provider_error { message; error_type = Some "server_error"; raw = r } ->
    message = "" && r = raw
  | Ollama_chunk _ | Ollama_parse_failed _ -> false
  | Ollama_provider_error { error_type = None; _ } -> false
  | Ollama_provider_error { error_type = Some _; _ } -> false
;;

let%test "parse_ollama_ndjson_chunk: done with zero token counts keeps chunk" =
  let line =
    {|{"model":"qwen3:8b","message":{"role":"assistant","content":""},
       "done_reason":"stop","done":true,
       "prompt_eval_count":0,"eval_count":0}|}
  in
  match parse_ollama_ndjson_chunk line with
  | Ollama_chunk c -> c.oll_is_done && c.oll_usage = None
  | Ollama_parse_failed _ | Ollama_provider_error _ -> false
;;

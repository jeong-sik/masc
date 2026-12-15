(** OpenAI-compatible response parsing.

    Parses JSON responses from Openai Chat Completions API into
    agent_core Types (api_response, api_usage).

    @since 0.92.0 extracted from Backend_openai *)

open Types

(* A normal blank-content 200 fails closed as [Empty_completion] with response
   identity. Refusal, truncation and interruption carry their own terminal
   meaning, independently of whether the provider produced text. *)
type empty_completion =
  { id : string
  ; model : string
  ; stop_reason : Types.stop_reason
  ; usage : Types.api_usage option
  ; telemetry : Types.inference_telemetry option
  }

type parse_error =
  | Provider_error of
      { message : string
      ; error_type : string option
      ; provider_status : Types.provider_status option
      ; report : Types.provider_report
      }
  | Unreadable_response of string
  | Empty_completion of empty_completion

let parse_error_to_string = function
  | Provider_error { message; error_type = _; provider_status = _; report = _ } -> message
  | Unreadable_response message -> message
  | Empty_completion { stop_reason; model; _ } ->
    Printf.sprintf
      "empty completion (no thinking, text, or tool calls; model=%s, stop_reason=%s)"
      model
      (Types.stop_reason_to_string stop_reason)
;;

open Result.Syntax

let first_some a b =
  match a with
  | Some _ -> a
  | None -> b
;;

let json_float_number = function
  | `Float f -> Some f
  | `Int i -> Some (float_of_int i)
  | `Assoc _ | `List _ | `String _ | `Intlit _ | `Bool _ | `Null -> None
;;

let non_blank_json_string = function
  | `String s when not (Api_common.string_is_blank s) -> Some s
  | `String _ | `Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null ->
    None
;;

let reasoning_detail_of_json ~index = function
  | `Assoc fields as raw ->
    let text =
      match List.assoc_opt "text" fields with
      | Some text -> non_blank_json_string text
      | None -> None
    in
    Ok { raw; text }
  | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null ->
    Error (Printf.sprintf "malformed_reasoning_details:index:%d:not_object" index)
;;

let reasoning_details_of_message msg =
  match Json_util.assoc_member_opt "reasoning_details" msg with
  | None -> Ok None
  | Some (`List details) ->
    let rec loop index acc = function
      | [] -> Ok (Some (List.rev acc))
      | detail :: rest ->
        (match reasoning_detail_of_json ~index detail with
         | Ok parsed -> loop (index + 1) (parsed :: acc) rest
         | Error _ as error -> error)
    in
    loop 0 [] details
  | Some (`Assoc _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null) ->
    Error "malformed_reasoning_details:not_list"
;;

let reasoning_content_blocks_of_message_result msg =
  let open Yojson.Safe.Util in
  let reasoning_content = non_blank_json_string (msg |> member "reasoning_content") in
  let* reasoning_details = reasoning_details_of_message msg in
  match reasoning_details with
  | Some details -> Ok [ ReasoningDetails { reasoning_content; details } ]
  | None ->
    (match reasoning_content with
     | Some content -> Ok [ Thinking { signature = None; content } ]
     | None ->
       (match non_blank_json_string (msg |> member "reasoning") with
        | Some content -> Ok [ Thinking { signature = None; content } ]
        | None -> Ok []))
;;

let text_of_openai_content_block (block : Yojson.Safe.t) : string option =
  match block with
  | `String s -> Some s
  | `Assoc fields ->
    (match List.assoc_opt "text" fields with
     | Some (`String s) -> Some s
     | Some (`Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null) | None
       -> None)
  | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> None
;;

let text_content_of_openai_content = function
  | `String s -> s
  | `Null -> ""
  | `List blocks ->
    blocks |> List.filter_map text_of_openai_content_block |> String.concat ""
  | `Assoc _ | `Int _ | `Intlit _ | `Float _ | `Bool _ -> ""
;;

(* Mistral Large 4 (and mistral-small at effort "high", #38564) answer with a
   list-shaped message.content of chunk objects. A ThinkChunk carries its text
   inside a "thinking" array of {type:text} items and has no top-level "text"
   member, so [text_of_openai_content_block] reads nothing from it -- the
   visible answer survives alone. The chunk's own text is the reasoning trace.
   Reading by member shape, not by the "type" string, mirrors how the text
   block reader works and keeps this a structural parse. *)
let thinking_text_of_openai_content_block (block : Yojson.Safe.t) : string option =
  match block with
  | `Assoc fields ->
    (match List.assoc_opt "thinking" fields with
     | Some (`List items) ->
       let text =
         items
         |> List.filter_map
              (fun (item : Yojson.Safe.t) ->
                 match item with
                 | `Assoc item_fields ->
                   (match List.assoc_opt "text" item_fields with
                    | Some (`String s) -> Some s
                    | Some (`Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
                    | None -> None)
                 | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> None)
         |> String.concat ""
       in
       if String.equal text "" then None else Some text
     | Some (`Assoc _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null) | None
       -> None)
  | `String _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> None
;;

let chunk_list_thinking_of_openai_content (content : Yojson.Safe.t) : string =
  match content with
  | `List blocks ->
    blocks |> List.filter_map thinking_text_of_openai_content_block |> String.concat ""
  | `String _ | `Assoc _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> ""
;;

let parse_base64_data_uri raw =
  let s = String.trim raw in
  let prefix = "data:" in
  if not (String.starts_with ~prefix s)
  then None
  else (
    match String.index_opt s ',' with
    | None -> None
    | Some comma ->
      let header = String.sub s 5 (comma - 5) in
      let payload = String.sub s (comma + 1) (String.length s - comma - 1) |> String.trim in
      if payload = ""
      then None
      else (
        let parts =
          String.split_on_char ';' header |> List.map (fun p -> String.lowercase_ascii (String.trim p))
        in
        match parts with
        | media_type :: params
          when String.contains media_type '/'
               && not (Api_common.string_is_blank media_type)
               && List.mem "base64" params -> Some (media_type, payload)
        | _ -> None))
;;

let image_source_of_url_string raw =
  let trimmed = String.trim raw in
  if trimmed = ""
  then None
  else (
    match parse_base64_data_uri trimmed with
    | Some (media_type, b64) -> Some (media_type, Base64 b64)
    | None ->
      if String.starts_with ~prefix:"http://" trimmed
         || String.starts_with ~prefix:"https://" trimmed
      then (
        let media_type =
          Option.value
            (Api_common.infer_image_mime_of_url_opt trimmed)
            ~default:Api_common.unknown_media_type
        in
        Some (media_type, Url trimmed))
      else None)
;;

let image_source_of_openai_image_item = function
  | `Assoc fields ->
    let url_opt =
      match List.assoc_opt "image_url" fields with
      | Some (`String s) -> Some s
      | Some (`Assoc img_fields) ->
        (match List.assoc_opt "url" img_fields with
         | Some (`String s) -> Some s
         | _ -> None)
      | Some (`List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null) | None ->
        (match List.assoc_opt "type" fields, List.assoc_opt "url" fields with
         | Some (`String ("image_url" | "image")), Some (`String s) -> Some s
         | _ -> None)
    in
    (match url_opt with
     | Some raw -> image_source_of_url_string raw
     | None ->
       (match List.assoc_opt "b64_json" fields with
        | Some (`String b64) when not (Api_common.string_is_blank b64) ->
          let trimmed_b64 = String.trim b64 in
          let media_type =
            match List.assoc_opt "mime_type" fields with
            | Some (`String m) when not (Api_common.string_is_blank m) -> String.trim m
            | _ ->
              Option.value
                (Api_common.sniff_image_mime_of_base64 trimmed_b64)
                ~default:Api_common.unknown_media_type
          in
          Some (media_type, Base64 trimmed_b64)
        | _ -> None))
  | `String raw -> image_source_of_url_string raw
  | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> None
;;

let image_sources_of_openai_json = function
  | `List items -> List.filter_map image_source_of_openai_image_item items
  | `Assoc _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> []
;;

let parse_tool_call_string_field ~tool_index ~field json =
  let open Yojson.Safe.Util in
  match json |> member field |> to_string_option with
  | Some value when not (Api_common.string_is_blank value) -> Ok value
  | Some _ | None ->
    Error (Printf.sprintf "malformed_tool_call:index:%d:missing_%s" tool_index field)
;;

let parse_tool_call_function ~tool_index json =
  let open Yojson.Safe.Util in
  match json |> member "function" with
  | `Assoc _ as fn -> Ok fn
  | `Null | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ ->
    Error (Printf.sprintf "malformed_tool_call:index:%d:missing_function" tool_index)
;;

(* A call with an id and a name whose argument text is not one JSON object is
   something the model sent: it leaves [content] for [unreadable_tool_uses],
   and the rest of the response stands. The text came whole in this body, so
   there is no stream assembly to report. *)
let parse_tool_call ~tool_index tc =
  let* id = parse_tool_call_string_field ~tool_index ~field:"id" tc in
  let* fn = parse_tool_call_function ~tool_index tc in
  let* name = parse_tool_call_string_field ~tool_index ~field:"name" fn in
  let* raw_arguments = parse_tool_call_string_field ~tool_index ~field:"arguments" fn in
  match Tool_call_input.parse_object raw_arguments with
  | Ok (input, _dropped) -> Ok (Either.Left (ToolUse { id; name; input }))
  | Error arguments_problem ->
    Ok
      (Either.Right
         ({ tool_use_id = id
          ; tool_name = name
          ; tool_use_ordinal = tool_index
          ; arguments = raw_arguments
          ; arguments_problem
          ; arguments_assembly = None
          }
          : Types.unreadable_tool_use))
;;

let parse_tool_calls_field = function
  | `Null -> Ok ([], [])
  | `List calls ->
    let rec loop readable unreadable index = function
      | [] -> Ok (List.rev readable, List.rev unreadable)
      | tc :: rest ->
        (match parse_tool_call ~tool_index:index tc with
         | Ok (Either.Left tool_call) ->
           loop (tool_call :: readable) unreadable (index + 1) rest
         | Ok (Either.Right call) -> loop readable (call :: unreadable) (index + 1) rest
         | Error _ as error -> error)
    in
    loop [] [] 0 calls
  | `Assoc _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ ->
    Error "malformed_tool_calls:not_list"
;;

let member_int_fallback json field_names =
  let open Yojson.Safe.Util in
  let rec loop = function
    | [] -> None
    | key :: rest ->
      (match json |> member key |> to_int_option with
       | Some _ as value -> value
       | None -> loop rest)
  in
  loop field_names
;;

let member_float_fallback json field_names =
  let open Yojson.Safe.Util in
  let rec loop = function
    | [] -> None
    | key :: rest ->
      let value = json_float_number (json |> member key) in
      (match value with
       | Some _ -> value
       | None -> loop rest)
  in
  loop field_names
;;

let derive_ms token_count tok_per_sec =
  match token_count, tok_per_sec with
  | Some n, Some v when v > 0.0 -> Some (float_of_int n /. v *. 1000.0)
  | Some _, Some _ | Some _, None | None, Some _ | None, None -> None
;;

(* A finite, non-negative dollar amount. A negative, infinite or non-numeric
   value is not an amount, so the field reads as absent. *)
let parse_non_negative_cost = function
  | `Float amount when Float.is_finite amount && amount >= 0.0 -> Some amount
  | `Int amount when amount >= 0 -> Some (float_of_int amount)
  | `Intlit raw ->
    (match float_of_string_opt raw with
     | Some amount when Float.is_finite amount && amount >= 0.0 -> Some amount
     | Some _ | None -> None)
  | `Float _ | `Int _ | `Null | `Bool _ | `String _ | `List _ | `Assoc _ -> None
;;

(* What an OpenAI-compatible gateway says one request spent, read from its own
   [usage.opencode] object (OpenCode reports [billing_source], [list_cost] and,
   for Go plans, [allowance] there). A field that is absent or not a valid
   amount is [None]; with no usable field the whole value is [None], so a
   record of three [None]s is never built. The amounts are kept as reported:
   nothing is filled from a price table. *)
let reported_gateway_spend_of_usage usage : Types.reported_gateway_spend option =
  let open Yojson.Safe.Util in
  match usage |> member "opencode" with
  | `Assoc _ as opencode ->
    let billing_source =
      match member "billing_source" opencode with
      | `String label when not (String.equal (String.trim label) "") ->
        Some (Types.Gateway_billing_source.of_string label)
      | `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ ->
        None
    in
    let list_cost_usd = parse_non_negative_cost (member "list_cost" opencode) in
    let allowance_usd = parse_non_negative_cost (member "allowance" opencode) in
    if Option.is_none billing_source
       && Option.is_none list_cost_usd
       && Option.is_none allowance_usd
    then None
    else Some { Types.billing_source; list_cost_usd; allowance_usd }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

(* Streaming usage objects are partial updates: an absent counter is not zero. *)
let delta_usage_of_openai_json json : Types.delta_usage option =
  let open Yojson.Safe.Util in
  let usage = json |> member "usage" in
  if usage = `Null then None
  else
    let prompt_details =
      match usage |> member "prompt_tokens_details" with
      | `Assoc _ as details -> Some details
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
    in
    let clamp_opt = Option.map Json_util.clamp_non_negative in
    let input_tokens =
      member_int_fallback usage [ "prompt_tokens"; "input_tokens" ] |> clamp_opt
    in
    let cached_tokens =
      match member_int_fallback usage [ "prompt_cache_hit_tokens" ] with
      | Some _ as count -> clamp_opt count
      | None ->
        (match
           Option.bind prompt_details (fun details ->
             member_int_fallback details [ "cached_tokens" ])
         with
         | Some _ as count -> clamp_opt count
         | None ->
           (* llama-server reports KV-cache reuse in top-level [timings.cache_n]
              without populating [prompt_tokens_details.cached_tokens]; its
              [usage.prompt_tokens] includes [cache_n], so only admit values in
              [0 .. prompt_tokens]. *)
           let raw_cache_n =
             match json |> member "timings" with
             | `Assoc _ as timings -> member_int_fallback timings [ "cache_n" ]
             | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
           in
           (match raw_cache_n, input_tokens with
            | Some n, Some pt when n >= 0 && n <= pt -> Some n
            | Some _, (Some _ | None) | None, (Some _ | None) -> None))
    in
    let cache_creation_input_tokens =
      Option.bind prompt_details (fun details ->
        member_int_fallback details [ "cache_write_tokens" ])
      |> clamp_opt
    in
    let cache_write_breakdown =
      match prompt_details with
      | Some details ->
        (match details |> member "cache_write_tokens_details" with
         | `Assoc _ as ttl_details ->
           let default_tokens =
             member_int_fallback ttl_details [ "ttl_30m_tokens" ] |> clamp_opt
           in
           let extended_tokens =
             member_int_fallback ttl_details [ "ttl_12h_tokens" ] |> clamp_opt
           in
           (match default_tokens, extended_tokens with
            | None, None -> None
            | Some _, _ | _, Some _ ->
              Some
                { Types.provider_default_input_tokens = Option.value default_tokens ~default:0
                ; one_hour_input_tokens = 0
                ; twelve_hour_input_tokens = Option.value extended_tokens ~default:0
                })
         | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None)
      | None -> None
    in
    let reasoning_tokens =
      match usage |> member "completion_tokens_details" with
      | `Assoc _ as details ->
        member_int_fallback details [ "reasoning_tokens" ] |> clamp_opt
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
    in
    let direct_cost = parse_non_negative_cost (member "cost" usage) in
    let cost_usd =
      (* OpenRouter BYOK responses report OpenRouter's fee (often 0.0) in
         [usage.cost] and the actual upstream provider charge in
         [usage.cost_details.upstream_inference_cost]. Non-BYOK responses
         already carry the full charge in [usage.cost] and must stay untouched. *)
      match member "is_byok" usage with
      | `Bool true ->
        let upstream_cost =
          match member "cost_details" usage with
          | `Assoc _ as details ->
            parse_non_negative_cost (member "upstream_inference_cost" details)
          | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
        in
        (match direct_cost, upstream_cost with
         | Some c, Some u ->
           let total = c +. u in
           if Float.is_finite total then Some total else None
         | None, Some u -> Some u
         | Some c, None -> Some c
         | None, None -> None)
      | `Bool false | `Null | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ | `Assoc _ ->
        direct_cost
    in
    Some
      { input_tokens
      ; output_tokens =
          member_int_fallback usage [ "completion_tokens"; "output_tokens" ] |> clamp_opt
      ; cache_creation_input_tokens
      ; cache_read_input_tokens = cached_tokens
      ; cost_usd
      ; reasoning_tokens
      ; cache_write_lifetime = None
      ; cache_write_breakdown
      ; gateway_spend = reported_gateway_spend_of_usage usage
      }
;;

let usage_of_openai_json json : Types.api_usage option =
  Option.map
    (fun (usage : Types.delta_usage) ->
      { input_tokens = Option.value usage.input_tokens ~default:0
      ; output_tokens = Option.value usage.output_tokens ~default:0
      ; cache_creation_input_tokens = Option.value usage.cache_creation_input_tokens ~default:0
      ; cache_read_input_tokens = Option.value usage.cache_read_input_tokens ~default:0
      ; cost_usd = usage.cost_usd
      })
    (delta_usage_of_openai_json json)
;;

(** Extract provider-reported inference telemetry from the raw JSON.
    llama-server populates [timings] and [system_fingerprint];
    cloud providers return [None] for those fields. *)
let telemetry_of_openai_json json =
  let open Yojson.Safe.Util in
  let usage = json |> member "usage" in
  let usage_int keys = if usage = `Null then None else member_int_fallback usage keys in
  let usage_float keys =
    if usage = `Null then None else member_float_fallback usage keys
  in
  let system_fingerprint = json |> member "system_fingerprint" |> to_string_option in
  let upstream_provider = non_blank_json_string (json |> member "provider") in
  let t = json |> member "timings" in
  let prompt_n =
    first_some
      (if t = `Null then None else member_int_fallback t [ "prompt_n" ])
      (usage_int [ "prompt_tokens"; "input_tokens" ])
  in
  let prompt_per_second =
    first_some
      (if t = `Null
       then None
       else member_float_fallback t [ "prompt_per_second"; "prompt_tps" ])
      (first_some
         (member_float_fallback json [ "prompt_tps" ])
         (usage_float [ "prompt_tps"; "prompt_per_second" ]))
  in
  let predicted_n =
    first_some
      (if t = `Null then None else member_int_fallback t [ "predicted_n" ])
      (usage_int [ "completion_tokens"; "output_tokens" ])
  in
  let predicted_per_second =
    first_some
      (if t = `Null
       then None
       else member_float_fallback t [ "predicted_per_second"; "generation_tps" ])
      (first_some
         (member_float_fallback json [ "generation_tps" ])
         (usage_float [ "generation_tps"; "predicted_per_second" ]))
  in
  let timings =
    if t = `Null && prompt_per_second = None && predicted_per_second = None
    then None
    else
      Some
        { Types.prompt_n
        ; prompt_ms =
            first_some
              (if t = `Null then None else member_float_fallback t [ "prompt_ms" ])
              (derive_ms prompt_n prompt_per_second)
        ; prompt_per_second
        ; predicted_n
        ; predicted_ms =
            first_some
              (if t = `Null then None else member_float_fallback t [ "predicted_ms" ])
              (derive_ms predicted_n predicted_per_second)
        ; predicted_per_second
        ; cache_n = (if t = `Null then None else member_int_fallback t [ "cache_n" ])
        }
  in
  let reasoning_tokens =
    if usage = `Null
    then None
    else (
      let details = usage |> member "completion_tokens_details" in
      if details = `Null
      then None
      else details |> member "reasoning_tokens" |> to_int_option)
  in
  let delta_usage = delta_usage_of_openai_json json in
  let cache_write_breakdown =
    Option.bind delta_usage (fun (usage : Types.delta_usage) ->
      usage.cache_write_breakdown)
  in
  let reported_gateway_spend =
    Option.bind delta_usage (fun (usage : Types.delta_usage) -> usage.gateway_spend)
  in
  let peak_memory_gb =
    first_some
      (member_float_fallback json [ "peak_memory"; "peak_memory_gb" ])
      (usage_float [ "peak_memory"; "peak_memory_gb" ])
  in
  Some
    { Types.default_inference_telemetry with
      system_fingerprint
    ; timings
    ; reasoning_tokens
    ; peak_memory_gb
    ; upstream_provider
    ; cache_write_breakdown
    ; reported_gateway_spend
    }
;;

let provider_error (envelope : Openai_error_envelope.t) =
  Provider_error
    { message = envelope.message
    ; error_type = envelope.error_type
    ; provider_status = envelope.provider_status
    ; report = envelope.report
    }
;;

let unreadable_response message = Unreadable_response message

(** Parse an already-parsed OpenAI-compatible JSON response into an
    [api_response]. Returns [Error (Provider_error _)] when the provider
    reported an error -- a top-level [error] object or string, or a choice
    that finished with [error] -- and [Error (Unreadable_response _)] when the
    body is not a response this parser can read: no [finish_reason], malformed
    tool calls or reasoning, or a top-level [error] that is neither an object
    nor a string.

    [content_inline_reasoning] is the catalog-declared contract for reasoning
    embedded in the content channel (see
    {!Capabilities.capabilities.content_inline_reasoning}); when it is
    [Think_tags], [message.content] is split through {!Inline_reasoning_split}
    so tagged reasoning becomes a [Thinking] block instead of leaking into the
    visible [Text] answer. The default keeps every byte of [content] in [Text],
    byte-identical to the pre-split behavior. *)
let parse_openai_response_result_json_raw
      ?(content_inline_reasoning = Capabilities.No_content_inline_reasoning)
      (raw_json : Yojson.Safe.t)
  =
  let open Yojson.Safe.Util in
  let json =
    match raw_json with
    | `List (first :: _) -> first
    | `List [] -> raw_json
    | other -> other
  in
  try
    match json with
    | `Assoc _ ->
      (match json |> member "error" with
       | `Null ->
         let* choice =
           match json |> member "choices" with
           | `List ((`Assoc _ as choice) :: _) -> Ok choice
           | `List (_ :: _) ->
             Error (unreadable_response "malformed_openai_response:choice_not_object")
           | `List [] ->
             Error (unreadable_response "malformed_openai_response:empty_choices")
           | `Null | `Assoc _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ ->
             Error (unreadable_response "malformed_openai_response:missing_choices")
         in
         let* finish_reason =
           match choice |> member "finish_reason" |> to_string_option with
           | Some finish_reason -> Ok finish_reason
           | None ->
             Error (unreadable_response "malformed_openai_response:missing_finish_reason")
         in
         let* () =
           if Stop_reason_wire.is_provider_error_finish finish_reason
           then
             Error
               (provider_error
                  (Openai_error_envelope.of_errored_choice
                     choice))
           else Ok ()
         in
         let* msg =
           match choice |> member "message" with
           | `Assoc _ as msg -> Ok msg
           | `Null | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ ->
             Error (unreadable_response "malformed_openai_response:missing_message")
         in
    let* has_refusal =
      Stop_reason_wire.refusal_of_json (msg |> member "refusal")
      |> Result.map_error (fun () -> unreadable_response "malformed_openai_response:refusal_not_string")
    in
    let text_content = text_content_of_openai_content (msg |> member "content") in
    let* tool_blocks, unreadable_tool_uses =
      parse_tool_calls_field (msg |> member "tool_calls")
      |> Result.map_error unreadable_response
    in
    (* Ollama uses "reasoning"; OpenAI-compatible providers commonly use
       "reasoning_content"; MiniMax split mode may return "reasoning_details".
       MiniMax split reasoning stays as [ReasoningDetails] so the original
       provider message shape can be replayed without overloading visible or
       redacted thinking channels. Other reasoning text stays [Thinking]. *)
    let* thinking_blocks =
      reasoning_content_blocks_of_message_result msg |> Result.map_error unreadable_response
    in
    (* Reasoning that arrived as ThinkChunk objects inside message.content
       joins the same [Thinking] channel as reasoning_content: one trace, one
       type. It reads regardless of the row's inline-reasoning declaration
       because the chunk shape is the wire's own statement, not a policy. *)
    let thinking_blocks =
      let chunk_thinking = chunk_list_thinking_of_openai_content (msg |> member "content") in
      if Api_common.string_is_blank chunk_thinking then thinking_blocks
      else
        thinking_blocks @ [ Thinking { signature = None; content = chunk_thinking } ]
    in
    (* Models declaring [Think_tags] (e.g. GLM served through ollama-cloud,
       Qwen3 chat-template runtimes) embed part of their reasoning inside
       [message.content] itself. Feed the complete string through the same
       splitter the streaming path uses; [flush] releases an unterminated
       open tag as reasoning, so a reasoning-only turn stays typed [Thinking]
       and never lands in visible [Text]. *)
    let inline_content_blocks =
      match content_inline_reasoning with
      | Capabilities.Think_tags | Capabilities.Think_tags_with_chat_replay ->
        let splitter = Inline_reasoning_split.create () in
        let head = Inline_reasoning_split.feed_segments splitter text_content in
        let tail = Inline_reasoning_split.flush_segments splitter in
        let pieces = head @ tail in
        List.map (function
          | Inline_reasoning_split.Text text -> Text text
          | Inline_reasoning_split.Reasoning content -> Thinking { signature = None; content }) pieces
      | Capabilities.No_content_inline_reasoning | Capabilities.Content_chunks ->
        if Api_common.string_is_blank text_content then [] else [ Text text_content ]
    in
    let image_blocks =
      let from_images = image_sources_of_openai_json (msg |> member "images") in
      let from_content = image_sources_of_openai_json (msg |> member "content") in
      (from_images @ from_content)
      |> List.map (fun (media_type, source) -> Image { media_type; source })
    in
    let content = thinking_blocks @ inline_content_blocks @ image_blocks @ tool_blocks in
    let* inline_content_replay =
      match content_inline_reasoning, msg |> member "content" with
      | Capabilities.Think_tags_with_chat_replay, `String raw_content ->
        Inline_content_replay.make ~content ~raw_content
          ~block_indices:(List.mapi (fun index _ -> List.length thinking_blocks + index) inline_content_blocks)
        |> Result.map Option.some |> Result.map_error unreadable_response
      | ( Capabilities.No_content_inline_reasoning
        | Capabilities.Think_tags
        | Capabilities.Think_tags_with_chat_replay
        | Capabilities.Content_chunks )
        , _ -> Ok None
    in
    let telemetry = match telemetry_of_openai_json json, inline_content_replay with
      | None, None -> None
      | existing, _ -> Some { (Option.value existing ~default:default_inference_telemetry) with inline_content_replay } in
    let stop_reason =
      (* SSOT: Stop_reason_wire owns the wire finish-reason -> stop_reason table
         and the StopToolUse => has-tool-block invariant (previously duplicated
         here and in the streaming chunk handler with divergent guards). *)
      Stop_reason_wire.of_finish
        (Stop_reason_wire.wire_finish_of_string finish_reason)
        ~has_tool_blocks:(tool_blocks <> [] || unreadable_tool_uses <> [])
      |> Stop_reason_wire.with_refusal ~has_refusal
    in
    (* A call the length limit cut off is unfinished, not unreadable: telling
       the model its arguments were not one JSON object would be false, so it
       is dropped. The stop reason still says the response was cut. *)
    let unreadable_tool_uses =
      if stop_reason = MaxTokens then [] else unreadable_tool_uses
    in
    let model = Cli_common_json.member_str "model" json in
    let delta_usage = delta_usage_of_openai_json json in
    let cache_creation_input_tokens =
      Option.bind delta_usage (fun (u : Types.delta_usage) ->
        u.cache_creation_input_tokens)
    in
    let cache_read_input_tokens =
      Option.bind delta_usage (fun (u : Types.delta_usage) -> u.cache_read_input_tokens)
    in
    Ok
      { id = Cli_common_json.member_str "id" json
      ; model
      ; unreadable_tool_uses
      ; stop_reason
      ; content
      ; usage = usage_of_openai_json json
      ; telemetry =
          Some
            (Types.with_reported_cache_usage
               ~cache_creation_input_tokens
               ~cache_read_input_tokens
               (Some (Types.with_reported_model ~model telemetry)))
      }
       | err ->
         (match Openai_error_envelope.of_error_value err with
          | Some envelope -> Error (provider_error envelope)
          | None -> Error (unreadable_response "malformed_openai_response:error_not_object_or_string")))
    | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null ->
      Error (unreadable_response "malformed_openai_response:not_object")
  with
  | Yojson.Safe.Util.Type_error (msg, _) | Yojson.Safe.Util.Undefined (msg, _) ->
    Error (unreadable_response msg)
;;

(* Preserve only authoritative policy/truncation stops without content.
   Other empty turns still need the existing Empty_completion classification:
   context overflow recovers there, and unknown/missing-tool stops cannot
   silently become a successful empty turn. *)
let parse_openai_response_result_json
      ?(content_inline_reasoning = Capabilities.No_content_inline_reasoning)
      raw_json
  =
  match parse_openai_response_result_json_raw ~content_inline_reasoning raw_json with
  | Error _ as error -> error
  | Ok ({ content = []; id; model; unreadable_tool_uses = []; stop_reason; usage; telemetry } : Types.api_response)
    as response ->
    (match stop_reason with
     | EndTurn | StopToolUse | StopSequence | ContextWindowExceeded
     | PauseTurn | Compaction | UnmatchedToolCalls | Unknown _ ->
       Error (Empty_completion { id; model; stop_reason; usage; telemetry })
     | MaxTokens | Refusal | ContentFilter | RepetitionTruncation -> response)
  | Ok resp -> Ok resp
;;

(** [parse_openai_response_result] parses [json_str] then delegates to
    {!parse_openai_response_result_json}.  Callers that already hold the
    parsed [Yojson.Safe.t] (e.g. {!Backend_glm.parse_response_result}, which also
    error-checks and reasoning-extracts from the same body) should call
    {!parse_openai_response_result_json} directly to avoid re-parsing. *)
let parse_openai_response_result
      ?(content_inline_reasoning = Capabilities.No_content_inline_reasoning)
      json_str
  =
  match Json_util.from_string_bounded json_str with
  | Ok json -> parse_openai_response_result_json ~content_inline_reasoning json
  | Error detail -> Error (Unreadable_response detail)
;;

let%test "missing finish reason is not synthesized as stop" =
  match
    parse_openai_response_result
      {|{"id":"chat-1","model":"m","choices":[{"message":{"content":"ok"}}]}|}
  with
  | Error (Unreadable_response "malformed_openai_response:missing_finish_reason") -> true
  | Error (Provider_error _) | Ok _ | Error (Unreadable_response _) | Error (Empty_completion _) -> false
;;

let%test "a top-level error that is neither an object nor a string is unreadable" =
  match parse_openai_response_result {|{"error":502}|} with
  | Error (Unreadable_response "malformed_openai_response:error_not_object_or_string") ->
    true
  | Error (Provider_error _) | Ok _ | Error (Unreadable_response _) | Error (Empty_completion _) -> false
;;

let%test "an error finish with no object says the generation was interrupted" =
  match
    parse_openai_response_result
      {|{"id":"c","model":"m","choices":[{"index":0,"finish_reason":"error","message":{"content":"partial"}}]}|}
  with
  | Error (Provider_error { report = Types.Unstated_errored_choice; provider_status = None; _ })
    -> true
  | Error
      (Provider_error { report = Types.Provider_stated | Types.Unstated_errored_choice; _ })
  | Ok _
  | Error (Unreadable_response _)
  | Error (Empty_completion _) -> false
;;

let%test "an error finish carries the envelope's type and provider condition" =
  match
    parse_openai_response_result
      {|{"id":"c","model":"m","choices":[{"index":0,"finish_reason":"error","message":{"content":"partial"},"error":{"code":503,"message":"overloaded","metadata":{"error_type":"provider_overloaded"}}}]}|}
  with
  | Error
      (Provider_error
        { message = "overloaded"
        ; error_type = Some "provider_overloaded"
        ; provider_status =
            Some
              { Types.status = 503
              ; error_body =
                  {|{"error":{"code":503,"message":"overloaded","metadata":{"error_type":"provider_overloaded"}}}|}
              }
        ; report = Types.Provider_stated
        }) -> true
  | Error
      (Provider_error { report = Types.Provider_stated | Types.Unstated_errored_choice; _ })
  | Ok _
  | Error (Unreadable_response _)
  | Error (Empty_completion _) -> false
;;

let%test "usage_of_openai_json supports mlx_vlm input/output token fields" =
  let json =
    `Assoc
      [ ( "usage"
        , `Assoc
            [ "input_tokens", `Int 11; "output_tokens", `Int 5; "total_tokens", `Int 16 ]
        )
      ]
  in
  match usage_of_openai_json json with
  | Some u -> u.input_tokens = 11 && u.output_tokens = 5
  | None -> false
;;

let%test "telemetry_of_openai_json synthesizes timings from mlx_vlm usage" =
  let json =
    `Assoc
      [ ( "usage"
        , `Assoc
            [ "input_tokens", `Int 11
            ; "output_tokens", `Int 5
            ; "prompt_tps", `Float 21.55
            ; "generation_tps", `Float 81.56
            ] )
      ; "peak_memory", `Float 52.66
      ]
  in
  match telemetry_of_openai_json json with
  | Some { timings = Some t; peak_memory_gb = Some peak; _ } ->
    t.prompt_n = Some 11
    && t.predicted_n = Some 5
    && Option.value ~default:0.0 t.prompt_per_second > 21.5
    && Option.value ~default:0.0 t.predicted_per_second > 81.5
    && Option.value ~default:0.0 t.prompt_ms > 500.0
    && Option.value ~default:0.0 t.predicted_ms > 60.0
    && peak = 52.66
  | Some { timings = None; _ }
  | Some { timings = Some _; peak_memory_gb = None; _ }
  | None -> false
;;

let%test "telemetry_of_openai_json keeps timings none without timing signals" =
  let json =
    `Assoc [ "usage", `Assoc [ "prompt_tokens", `Int 11; "completion_tokens", `Int 5 ] ]
  in
  match telemetry_of_openai_json json with
  | Some { timings = None; peak_memory_gb = None; _ } -> true
  | Some { timings = Some _; _ }
  | Some { timings = None; peak_memory_gb = Some _; _ }
  | None -> false
;;

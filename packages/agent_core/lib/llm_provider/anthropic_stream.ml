open Types

let event_type_of_payload event_type json : (string, string) result =
  match json with
  | `Assoc fields ->
    (match event_type with
     | Some value when not (Api_common.string_is_blank value) -> Ok value
     | Some _ -> Error "sse_event_type_blank"
     | None ->
       (match List.assoc_opt "type" fields with
        | Some (`String value) when not (Api_common.string_is_blank value) -> Ok value
        | Some (`String _) -> Error "sse_event_type_blank"
        | Some _ -> Error "sse_event_type_not_string"
        | None -> Error "sse_event_type_missing"))
  | _ -> Error "sse_payload_must_be_object"
;;

type frame =
  { event : sse_event
  ; cache_write_lifetime : cache_write_lifetime option
  ; cache_write_breakdown : Types.cache_write_breakdown option
  }

let single event = { event; cache_write_lifetime = None; cache_write_breakdown = None }

let parse_frame ?on_start ?on_usage_json event_type data_str =
  let open Yojson.Safe.Util in
  try
    let json = Json_util.from_string_bounded_exn data_str in
    match event_type_of_payload event_type json with
    | Error reason -> single (SSEParseFailed { raw = data_str; reason })
    | Ok evt_type ->
      (match evt_type with
       | "message_start" ->
         let msg = json |> member "message" in
         Option.iter (fun observe -> observe json) on_start;
         Option.iter (fun observe -> observe msg) on_usage_json;
         let id = msg |> member "id" |> to_string in
         let model = msg |> member "model" |> to_string in
         let usage, cache_write_lifetime, cache_write_breakdown =
           let u = msg |> member "usage" in
           if u = `Null
           then None, None, None
           else (
             let input_tokens =
               u |> member "input_tokens" |> to_int |> Json_util.clamp_non_negative
             in
             let cache_breakdown = Backend_anthropic.parse_cache_creation_usage u in
             let cache_creation_input_tokens =
               Option.value cache_breakdown.total_input_tokens ~default:0
               |> Json_util.clamp_non_negative
             in
             let cache_read_input_tokens =
               u
               |> member "cache_read_input_tokens"
               |> to_int_option
               |> Option.value ~default:0
               |> Json_util.clamp_non_negative
             in
             let output_tokens =
               Cli_common_json.member_int "output_tokens" u
               |> Json_util.clamp_non_negative
             in
             (* The start snapshot seeds every counter; a later cumulative
                message_delta replaces the ones it reports (#28903). *)
             let inclusive_input_tokens =
               Json_util.saturating_add_non_negative
                 input_tokens
                 (Json_util.saturating_add_non_negative
                    cache_creation_input_tokens
                    cache_read_input_tokens)
             in
             let usage =
               { Types.input_tokens = inclusive_input_tokens
               ; output_tokens
               ; cache_creation_input_tokens
               ; cache_read_input_tokens
               ; cost_usd = None
               }
             in
             Some usage, cache_breakdown.inferred_write_lifetime,
             cache_breakdown.cache_write_breakdown)
         in
         { event = MessageStart { id; model; usage }; cache_write_lifetime; cache_write_breakdown }
       | "content_block_start" ->
         let index = json |> member "index" |> to_int in
         let cb = json |> member "content_block" in
         let content_type = cb |> member "type" |> to_string in
         let tool_id =
           match content_type with
           | "redacted_thinking" -> cb |> member "data" |> to_string_option
           | _ -> cb |> member "id" |> to_string_option
         in
         let tool_name = cb |> member "name" |> to_string_option in
         let non_blank_tool_id =
           match tool_id with
           | Some id when not (Api_common.string_is_blank id) -> Some id
           | Some _ | None -> None
         in
         (match content_type, non_blank_tool_id with
          | "tool_use", None ->
            single
              (SSEParseFailed
                 { raw = Printf.sprintf "anthropic tool_use index %d" index
                 ; reason =
                     Printf.sprintf
                       "malformed_tool_use:index:%d:missing_provider_id"
                       index
                 })
          | "tool_use", Some tool_id ->
            single
              (ContentBlockStart
                 { index; content_type; tool_id = Some tool_id; tool_name })
          | _, _ -> single (ContentBlockStart { index; content_type; tool_id; tool_name }))
       | "content_block_delta" ->
         let index = json |> member "index" |> to_int in
         let delta_json = json |> member "delta" in
         let delta_type = delta_json |> member "type" |> to_string in
         let delta =
           match delta_type with
           | "text_delta" -> TextDelta (delta_json |> member "text" |> to_string)
           | "thinking_delta" ->
             ThinkingDelta (delta_json |> member "thinking" |> to_string)
           | "signature_delta" ->
             ThinkingSignatureDelta (delta_json |> member "signature" |> to_string)
           | "input_json_delta" ->
             InputJsonDelta (delta_json |> member "partial_json" |> to_string)
           | unknown_delta_type ->
             raise
               (Yojson.Safe.Util.Type_error
                  ( "unsupported content_block_delta type: " ^ unknown_delta_type
                  , delta_json ))
         in
         single (ContentBlockDelta { index; delta })
       | "content_block_stop" ->
         let index = json |> member "index" |> to_int in
         single (ContentBlockStop { index })
       | "message_delta" ->
         let delta = json |> member "delta" in
         let stop_reason =
           delta
           |> member "stop_reason"
           |> to_string_option
           |> Option.map stop_reason_of_string
         in
         Option.iter (fun observe -> observe json) on_usage_json;
         let usage : Types.delta_usage option =
           let u = json |> member "usage" in
           if u = `Null
           then None
           else (
             (* message_delta usage is wire-cumulative (official streaming
                contract): every reported field is the message's running
                total, so each is carried as present-or-absent for the
                accumulator to replace, never add (#28903). The wire's
                input_tokens is exclusive; when the delta reports it, the
                same report carries the cache components it accounts
                against, so the inclusive normalization uses those
                (an unreported cache field in that report reads as 0, the
                api_usage convention). *)
             let output_tokens =
               u |> member "output_tokens" |> to_int |> Json_util.clamp_non_negative
             in
             let cache_breakdown = Backend_anthropic.parse_cache_creation_usage u in
             let cache_creation_input_tokens =
               Option.map Json_util.clamp_non_negative cache_breakdown.total_input_tokens
             in
             let cache_read_input_tokens =
               u
               |> member "cache_read_input_tokens"
               |> to_int_option
               |> Option.map Json_util.clamp_non_negative
             in
             let input_tokens =
               u
               |> member "input_tokens"
               |> to_int_option
               |> Option.map (fun exclusive_input ->
                 let exclusive_input = Json_util.clamp_non_negative exclusive_input in
                 (* DET-OK: absent wire field is 0 by api_usage convention *)
                 Json_util.saturating_add_non_negative
                   exclusive_input
                   (Json_util.saturating_add_non_negative
                      (Option.value cache_creation_input_tokens ~default:0)
                      (* DET-OK: absent wire field is 0 by api_usage convention *)
                      (Option.value cache_read_input_tokens ~default:0)))
             in
             Some
               { Types.input_tokens
               ; output_tokens = Some output_tokens
               ; cache_creation_input_tokens
               ; cache_read_input_tokens
               ; cost_usd = None
               ; reasoning_tokens = None
               ; cache_write_lifetime = cache_breakdown.inferred_write_lifetime
               ; gateway_spend = None
               ; cache_write_breakdown = cache_breakdown.cache_write_breakdown
               })
         in
         single (MessageDelta { stop_reason; usage })
       | "message_stop" -> single MessageStop
       | "ping" -> single Ping
       | "error" ->
         let err = json |> member "error" in
         let message =
           match err |> member "message" |> to_string_option with
           | Some m -> m
           | None -> Openai_error_envelope.missing_message
         in
         let error_type = err |> member "type" |> to_string_option in
         single
           (SSEError
              { message
              ; error_type
              ; provider_status = None
              ; report = Types.Provider_stated
              ; raw = data_str
              })
       | other -> single (SSEUnknownEventType { event_type = other; raw = data_str }))
  with
  | Yojson.Safe.Util.Type_error (msg, _) ->
    single (SSEParseFailed { raw = data_str; reason = "type_error: " ^ msg })
  | Yojson.Json_error msg ->
    single (SSEParseFailed { raw = data_str; reason = "json_error: " ^ msg })
;;

let parse_event event_type raw = (parse_frame event_type raw).event

let parse_events ?on_start ?on_usage_json event_type raw =
  let frame = parse_frame ?on_start ?on_usage_json event_type raw in
  match frame.cache_write_lifetime, frame.cache_write_breakdown with
  | None, None -> [ frame.event ]
  | _ ->
    [ frame.event
    ; MessageDelta
        { stop_reason = None
        ; usage =
            Some
              { input_tokens = None
              ; output_tokens = None
              ; cache_creation_input_tokens = None
              ; cache_read_input_tokens = None
              ; cost_usd = None
              ; reasoning_tokens = None
              ; cache_write_lifetime = frame.cache_write_lifetime
              ; gateway_spend = None
              ; cache_write_breakdown = frame.cache_write_breakdown
              }
        }
    ]
;;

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
  ; after_start : Types.delta_usage option
  }

let single event = { event; after_start = None }

let one_frame ~start:_ json =
  let module Usage = Provider_http_codec.Token_usage in
  snd (Usage.anthropic_event Usage.empty json)
;;

let parse_frame ?on_start ?(observe_usage = one_frame) event_type data_str =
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
         let counts = observe_usage ~start:true msg in
         let id = msg |> member "id" |> to_string in
         let model = msg |> member "model" |> to_string in
         let usage =
           Option.map (fun input_tokens ->
             { input_tokens
             ; output_tokens = Option.value counts.output_tokens ~default:0
             ; cache_creation_input_tokens = Option.value counts.cache_creation_input_tokens ~default:0
             ; cache_read_input_tokens = Option.value counts.cache_read_input_tokens ~default:0
             ; cost_usd = None
             }) counts.input_tokens
         in
         let after_start =
           match usage, counts.cache_write_lifetime, counts.cache_write_breakdown with
           | None, _, _ when counts <> Types.empty_delta_usage ->
             (* A rejected inclusive sum cannot fit a flat MessageStart.
                Its independent output and cache observations still can. *)
             Some counts
           | Some _, _, _
             when Option.is_none counts.cache_creation_input_tokens
                  || Option.is_none counts.cache_read_input_tokens ->
             (* Undo only the flat start's cache placeholders. Otherwise
                a later rejection can retain a zero never reported. *)
             Some { Types.empty_delta_usage with
               cache_snapshot = true
             ; cache_creation_input_tokens = counts.cache_creation_input_tokens
             ; cache_read_input_tokens = counts.cache_read_input_tokens
             ; cache_write_lifetime = counts.cache_write_lifetime
             ; cache_write_breakdown = counts.cache_write_breakdown }
           | _, None, None -> None
           | _, Some _, _ | _, None, Some _ ->
             Some { Types.empty_delta_usage with
               cache_write_lifetime = counts.cache_write_lifetime
             ; cache_write_breakdown = counts.cache_write_breakdown }
         in
         { event = MessageStart { id; model; usage }; after_start }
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
         let usage =
           match json |> member "usage" with
           | `Null -> None
           | `Assoc _ -> Some (observe_usage ~start:false json)
           | other -> raise (Type_error ("expected Anthropic usage object", other))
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

let parse_events ?on_start ?observe_usage event_type raw =
  let frame = parse_frame ?on_start ?observe_usage event_type raw in
  match frame.after_start with
  | None -> [ frame.event ]
  | Some usage -> [ frame.event; MessageDelta { stop_reason = None; usage = Some usage } ]
;;

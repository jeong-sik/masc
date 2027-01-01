(* See responses_stream.mli for module rationale. *)

open Types
open Result.Syntax
module Frame = Responses_frame
module Lifecycle = Responses_lifecycle
module Output = Responses_output
module State = Openai_stream_state

type event =
  { name : string
  ; json : Yojson.Safe.t
  ; raw : string
  ; on_model_json : (Yojson.Safe.t -> unit) option
  ; on_usage_json : (Yojson.Safe.t -> unit) option
  ; on_terminal : (string -> unit) option
  }

let refused event reason = SSEParseFailed { raw = event.raw; reason }

let observe_usage event response =
  Option.iter (fun observe -> observe response) event.on_model_json;
  Option.iter (fun observe -> observe response) event.on_usage_json
;;

let place event : Output.place =
  { output_index = Frame.index "output_index" event.json
  ; item_id = Frame.string "item_id" event.json
  }
;;

(* {1 The response as a whole} *)

let created event (t : State.t) =
  let+ response_id =
    Lifecycle.created_id ~prior_id:t.response_id event.json
    |> Result.map_error (refused event)
  in
  let response = Yojson.Safe.Util.member "response" event.json in
  observe_usage event response;
  let usage = Responses_usage.reported response in
  (* All four counters in a flat start are integers, including reads and
     writes. Keep a sparse start sparse even if both token totals arrived. *)
  let initial = match usage with
    | Some ({ input_tokens = Some _; output_tokens = Some _
            ; cache_read_input_tokens = Some _; cache_creation_input_tokens = Some _
            ; _ } as reported) ->
      Responses_usage.counted reported
    | Some _ | None -> None
  in
  let start =
    MessageStart
      { id = Option.value response_id ~default:""
      ; model = Option.value (Frame.string "model" response) ~default:""
      ; usage = initial
      }
  in
  let t = State.emit start { t with response_id } in
  (* The start has room for the flat counters only. How long the cached tokens
     live is sent beside it: the event that ends the stream may omit usage. *)
  match usage, initial with
  | Some _, None | Some { cache_write_breakdown = Some _; _ }, Some _ ->
    State.emit (MessageDelta { stop_reason = None; usage }) t
  | Some _, Some _ | None, _ -> t
;;

(* While the answer is on its way only the model is worth knowing. *)
let observe_progress event status (t : State.t) =
  match event.on_model_json, t.response_id with
  | None, _ | Some _, None -> ()
  | Some observe, (Some _ as prior_id) ->
    (match Lifecycle.event_response ~event:event.name ~prior_id event.json with
     | Ok (response, (observed : Lifecycle.response), _) when observed.status = status ->
       observe response
     | Ok _ | Error _ -> ())
;;

let progressed event status t =
  observe_progress event status t;
  Ok t
;;

(* The response of an event that ends the stream. It has to be the response
   this stream began, in the status the event is named for. On a shared
   connection [on_terminal] learns of the end before the events are read, so
   there the event has to name itself and its response. *)
let ending event status (t : State.t) =
  let prior_id = t.response_id in
  let* response, (observed : Lifecycle.response), named =
    Lifecycle.event_response ~event:event.name ~prior_id event.json
    |> Result.map_error (refused event)
  in
  if observed.status <> status
  then Error (refused event "malformed_responses_lifecycle:event_status")
  else (
    match event.on_terminal with
    | None -> Ok response
    | Some settle when named && Option.is_some prior_id && Lifecycle.terminal observed ->
      settle event.raw;
      Ok response
    | Some _ ->
      Error (refused event "malformed_responses_lifecycle:unidentified_shared_terminal"))
;;

let stop response ~output_items (t : State.t) =
  let stop_reason =
    Frame.stop_reason ~refusal_seen:t.refusal_seen ~output_items response
  in
  State.emit (MessageDelta { stop_reason; usage = Responses_usage.reported response }) t
  |> State.emit MessageStop
;;

(* The usage is observed before the items: an answer whose items are refused
   was paid for as well. *)
let completed event t =
  let* response = ending event Responses_stop_reason.Completed t in
  observe_usage event response;
  let+ t, output_items = Output.response_done ~response_cut_off:false response t in
  stop response ~output_items t
;;

let incomplete event t =
  let* response = ending event Responses_stop_reason.Incomplete t in
  observe_usage event response;
  let+ t, output_items = Output.response_done ~response_cut_off:true response t in
  let reason = Option.value (Frame.incomplete_reason response) ~default:"incomplete" in
  State.emit (StreamIncomplete { reason }) t |> stop response ~output_items
;;

let provider_error event json =
  State.emit
    (SSEError
       { message = Frame.error_message json
       ; error_type = Frame.error_type json
       ; provider_status = None
       ; report = Provider_stated
       ; raw = event.raw
       })
;;

let failed event t =
  if Lifecycle.standalone_failure event.json
  then Ok (provider_error event event.json t)
  else
    let+ response = ending event Responses_stop_reason.Failed t in
    provider_error event response t
;;

let prompt_progress { json; _ } (t : State.t) =
  match
    ( Frame.string "response_id" json
    , Json_util.assoc_member_opt "processed_tokens" json
    , Json_util.assoc_member_opt "total_tokens" json )
  with
  | Some response_id, Some (`Int processed_tokens), Some (`Int total_tokens)
    when Option.equal String.equal t.response_id (Some response_id)
         && processed_tokens >= 0
         && processed_tokens <= total_tokens
         && total_tokens > 0 ->
    State.emit
      (PromptProgress (Processing_prompt { response_id; processed_tokens; total_tokens }))
      t
  | _ -> t
;;

(* {1 Pieces of an item} *)

let add_text event =
  Output.text (place event) ~content_index:(Frame.index "content_index" event.json)
;;

let text_delta event t =
  match Frame.string "delta" event.json with
  | None | Some "" -> Ok t
  | Some piece -> add_text event (TextDelta piece) t
;;

let text_done event t =
  match Frame.string "text" event.json with
  | None -> Ok t
  | Some text -> add_text event (TextSnapshot text) t
;;

let piece { json; _ } =
  Option.map (fun text -> Output.Piece text) (Frame.string "delta" json)
;;

let whole_part { json; _ } =
  Option.map (fun text -> Output.Whole_part text) (Frame.string "text" json)
;;

let reasoning event (channel : Responses_reasoning.channel) received =
  let part =
    match channel with
    | Full -> Frame.index "content_index" event.json
    | Summary -> Frame.index "summary_index" event.json
  in
  Output.reasoning (place event) ~channel ~part received
;;

let item_added { json; _ } t =
  let item = Yojson.Safe.Util.member "item" json in
  let place : Output.place =
    { output_index = Frame.index "output_index" json; item_id = Frame.string "id" item }
  in
  let open_tool kind =
    let call_id = Frame.string "call_id" item in
    Output.open_tool place ~kind ~call_id ~name:(Frame.string "name" item) t
  in
  match Frame.string "type" item with
  | Some "function_call" -> open_tool `Function
  | Some "custom_tool_call" -> open_tool `Custom
  | Some _ | None -> Output.claim place t
;;

let item_done { json; _ } =
  Output.item_done
    (Frame.index "output_index" json)
    (Yojson.Safe.Util.member "item" json)
;;

let arguments_delta event t =
  match Frame.string "delta" event.json with
  | None | Some "" -> Ok t
  | Some piece ->
    let call_id = Frame.string "call_id" event.json in
    Output.tool_arguments (place event) ~call_id piece t
;;

let image { json; _ } base64 : Output.image =
  { base64; format_hint = Frame.string "output_format" json }
;;

(* A preview never becomes content. One that this client could not show is
   refused already here. *)
let image_preview event t =
  let* t = Output.claim (place event) t in
  match Frame.nonblank "partial_image_b64" event.json with
  | None -> Ok t
  | Some base64 ->
    let+ (_ : string) = Output.image_media_type ~raw:event.raw (image event base64) in
    t
;;

let image_finished event t =
  let place = place event in
  let* t = Output.claim place t in
  let base64 =
    match Frame.nonblank "result" event.json with
    | Some _ as result -> result
    | None -> Frame.nonblank "image_base64" event.json
  in
  match base64 with
  | None -> Ok t
  | Some base64 ->
    Output.image ~raw:event.raw place.output_index (image event base64) t
;;

(* {1 Events by name} *)

let read event (t : State.t) =
  match event.name with
  | "response.created" -> created event t
  | "response.queued" -> progressed event Responses_stop_reason.Queued t
  | "response.in_progress" -> progressed event Responses_stop_reason.In_progress t
  | "response.prompt_progress" -> Ok (prompt_progress event t)
  | "response.completed" -> completed event t
  | "response.incomplete" -> incomplete event t
  | "response.failed" -> failed event t
  | "error" -> Ok (provider_error event event.json t)
  | "response.output_item.added" -> item_added event t
  | "response.output_item.done" -> item_done event t
  | "response.output_text.delta" -> text_delta event t
  | "response.output_text.done" -> text_done event t
  | "response.refusal.delta" | "response.refusal.done" -> Ok { t with refusal_seen = true }
  | "response.reasoning_text.delta" -> reasoning event Full (piece event) t
  | "response.reasoning_text.done" -> reasoning event Full (whole_part event) t
  | "response.reasoning_summary_text.delta" -> reasoning event Summary (piece event) t
  | "response.reasoning_summary_text.done" -> reasoning event Summary (whole_part event) t
  | "response.function_call_arguments.delta" -> arguments_delta event t
  | "response.image_generation_call.partial_image" -> image_preview event t
  | "response.image_generation_call.completed" -> image_finished event t
  (* What these say arrives in the events above as well. *)
  | "response.generation_progress"
  | "response.image_generation_call.in_progress"
  | "response.image_generation_call.generating"
  | "response.content_part.added"
  | "response.content_part.done"
  | "response.function_call_arguments.done"
  | "response.reasoning_summary_part.added"
  | "response.reasoning_summary_part.done" -> Ok t
  | event_type -> Ok (State.emit (SSEUnknownEventType { event_type; raw = event.raw }) t)
;;

let responses_sse_to_events
      ?on_model_json
      ?on_usage_json
      ?on_terminal
      stream
      event_type
      raw
  =
  let read_json json =
    let name =
      match event_type with
      | Some name when not (Api_common.string_is_blank name) -> name
      | Some _ | None -> Option.value (Frame.string "type" json) ~default:""
    in
    State.advance
      stream
      (read { name; json; raw; on_model_json; on_usage_json; on_terminal })
  in
  (* The event that ends the stream came before this mark. *)
  if String.equal raw Openai_wire.openai_done_sentinel
  then [], None
  else (
    match Json_util.decode_json_with read_json raw with
    | Ok result -> result
    | Error reason -> [ SSEParseFailed { raw; reason } ], None)
;;

(* See responses_stream.mli for module rationale. *)

open Types
open Result.Syntax
module Frame = Responses_frame
module Lifecycle = Responses_lifecycle
module Output = Responses_output

(* One event while it is read. *)
type t =
  { state : Openai_stream_state.openai_stream_state
  ; emit : sse_event -> unit
  ; event : string
  ; json : Yojson.Safe.t
  ; raw : string
  ; on_model_json : (Yojson.Safe.t -> unit) option
  ; on_usage_json : (Yojson.Safe.t -> unit) option
  ; on_terminal : (string -> unit) option
  }

let refused t reason = SSEParseFailed { raw = t.raw; reason }

let observe_usage t response =
  Option.iter (fun observe -> observe response) t.on_model_json;
  Option.iter (fun observe -> observe response) t.on_usage_json
;;

let place t : Output.place =
  { output_index = Frame.index "output_index" t.json
  ; item_id = Frame.string "item_id" t.json
  }
;;

(* {1 The response as a whole} *)

let created t =
  let+ id =
    Lifecycle.created_id ~prior_id:t.state.responses_response_id t.json
    |> Result.map_error (refused t)
  in
  t.state.responses_response_id <- id;
  let response = Yojson.Safe.Util.member "response" t.json in
  observe_usage t response;
  let usage = Responses_usage.reported response in
  t.emit
    (MessageStart
       { id = Option.value id ~default:""
       ; model = Option.value (Frame.string "model" response) ~default:""
       ; usage = Option.map Responses_usage.counted usage
       });
  (* The start has room for the flat counters only. How long the cached tokens
     live is sent beside it: the event that ends the stream may omit usage. *)
  match usage with
  | Some { cache_write_breakdown = Some _; _ } ->
    t.emit (MessageDelta { stop_reason = None; usage })
  | Some _ | None -> ()
;;

(* While the answer is on its way only the model is worth knowing. *)
let progressed t status =
  match t.on_model_json, t.state.responses_response_id with
  | None, _ | Some _, None -> ()
  | Some observe, (Some _ as prior_id) ->
    (match Lifecycle.event_response ~event:t.event ~prior_id t.json with
     | Ok (response, (observed : Lifecycle.response), _) when observed.status = status ->
       observe response
     | Ok _ | Error _ -> ())
;;

(* The response of an event that ends the stream. It has to be the response
   this stream began, in the status the event is named for. On a shared
   connection [on_terminal] learns of the end before the events are read, so
   there the event has to name itself and its response. *)
let ending t status =
  let prior_id = t.state.responses_response_id in
  let* response, (observed : Lifecycle.response), named =
    Lifecycle.event_response ~event:t.event ~prior_id t.json
    |> Result.map_error (refused t)
  in
  if observed.status <> status
  then Error (refused t "malformed_responses_lifecycle:event_status")
  else (
    match t.on_terminal with
    | None -> Ok response
    | Some settle when named && Option.is_some prior_id && Lifecycle.terminal observed ->
      settle t.raw;
      Ok response
    | Some _ -> Error (refused t "malformed_responses_lifecycle:unidentified_shared_terminal"))
;;

let stop t response ~output_items =
  observe_usage t response;
  t.emit
    (MessageDelta
       { stop_reason = Frame.stop_reason ~refusal_seen:t.state.refusal_seen ~output_items response
       ; usage = Responses_usage.reported response
       });
  t.emit MessageStop
;;

let completed t =
  let+ response = ending t Responses_stop_reason.Completed in
  let output_items = Output.response_done t.state t.emit ~response_cut_off:false response in
  stop t response ~output_items
;;

let incomplete t =
  let+ response = ending t Responses_stop_reason.Incomplete in
  let output_items = Output.response_done t.state t.emit ~response_cut_off:true response in
  let reason = Option.value (Frame.incomplete_reason response) ~default:"incomplete" in
  t.emit (StreamIncomplete { reason });
  stop t response ~output_items
;;

let provider_error t json =
  t.emit
    (SSEError
       { message = Frame.error_message json
       ; error_type = Frame.error_type json
       ; provider_status = None
       ; report = Provider_stated
       ; raw = t.raw
       })
;;

let failed t =
  if Lifecycle.standalone_failure t.json
  then Ok (provider_error t t.json)
  else Result.map (provider_error t) (ending t Responses_stop_reason.Failed)
;;

let prompt_progress t =
  match
    ( Frame.string "response_id" t.json
    , Json_util.assoc_member_opt "processed_tokens" t.json
    , Json_util.assoc_member_opt "total_tokens" t.json )
  with
  | Some response_id, Some (`Int processed_tokens), Some (`Int total_tokens)
    when Option.equal String.equal t.state.responses_response_id (Some response_id)
         && processed_tokens >= 0
         && processed_tokens <= total_tokens
         && total_tokens > 0 ->
    t.emit
      (PromptProgress (Processing_prompt { response_id; processed_tokens; total_tokens }))
  | _ -> ()
;;

(* {1 Pieces of an item} *)

let add_text t delta =
  let content_index = Frame.index "content_index" t.json in
  Output.text t.state t.emit (place t) ~content_index delta
;;

let text_delta t =
  match Frame.string "delta" t.json with
  | None | Some "" -> Ok ()
  | Some piece -> add_text t (TextDelta piece)
;;

let text_done t =
  match Frame.string "text" t.json with
  | None -> Ok ()
  | Some text -> add_text t (TextSnapshot text)
;;

let piece t = Option.map (fun text -> Output.Piece text) (Frame.string "delta" t.json)

let whole_part t =
  Option.map (fun text -> Output.Whole_part text) (Frame.string "text" t.json)
;;

let reasoning t (channel : Responses_reasoning.channel) received =
  let part =
    match channel with
    | Full -> Frame.index "content_index" t.json
    | Summary -> Frame.index "summary_index" t.json
  in
  Output.reasoning t.state t.emit (place t) ~channel ~part received
;;

let item_added t =
  let item = Yojson.Safe.Util.member "item" t.json in
  let output_index = Frame.index "output_index" t.json in
  let* () = Output.claim t.state { output_index; item_id = Frame.string "id" item } in
  let open_tool kind =
    Output.open_tool
      t.state
      t.emit
      output_index
      ~kind
      ~call_id:(Frame.string "call_id" item)
      ~name:(Frame.string "name" item)
  in
  match Frame.string "type" item with
  | Some "function_call" -> open_tool `Function
  | Some "custom_tool_call" -> open_tool `Custom
  | Some _ | None -> Ok ()
;;

let item_done t =
  let item = Yojson.Safe.Util.member "item" t.json in
  Output.item_done t.state t.emit (Frame.index "output_index" t.json) item
;;

let arguments_delta t =
  match Frame.string "delta" t.json with
  | None | Some "" -> Ok ()
  | Some piece ->
    let call_id = Frame.string "call_id" t.json in
    Output.tool_arguments t.state t.emit (place t) ~call_id piece
;;

let image t base64 : Output.image =
  { base64; format_hint = Frame.string "output_format" t.json }
;;

(* A preview never becomes content. One that this client could not show is
   refused already here. *)
let image_preview t =
  let* () = Output.claim t.state (place t) in
  match Frame.nonblank "partial_image_b64" t.json with
  | None -> Ok ()
  | Some base64 -> Result.map ignore (Output.image_media_type ~raw:t.raw (image t base64))
;;

let image_finished t =
  let place = place t in
  let* () = Output.claim t.state place in
  let base64 =
    match Frame.nonblank "result" t.json with
    | Some _ as result -> result
    | None -> Frame.nonblank "image_base64" t.json
  in
  match base64 with
  | None -> Ok ()
  | Some base64 ->
    Output.image t.state t.emit ~raw:t.raw place.output_index (image t base64)
;;

(* {1 Events by name} *)

let read t =
  match t.event with
  | "response.created" -> created t
  | "response.queued" -> Ok (progressed t Responses_stop_reason.Queued)
  | "response.in_progress" -> Ok (progressed t Responses_stop_reason.In_progress)
  | "response.prompt_progress" -> Ok (prompt_progress t)
  | "response.completed" -> completed t
  | "response.incomplete" -> incomplete t
  | "response.failed" -> failed t
  | "error" -> Ok (provider_error t t.json)
  | "response.output_item.added" -> item_added t
  | "response.output_item.done" -> item_done t
  | "response.output_text.delta" -> text_delta t
  | "response.output_text.done" -> text_done t
  | "response.refusal.delta" | "response.refusal.done" ->
    Ok (t.state.refusal_seen <- true)
  | "response.reasoning_text.delta" -> reasoning t Full (piece t)
  | "response.reasoning_text.done" -> reasoning t Full (whole_part t)
  | "response.reasoning_summary_text.delta" -> reasoning t Summary (piece t)
  | "response.reasoning_summary_text.done" -> reasoning t Summary (whole_part t)
  | "response.function_call_arguments.delta" -> arguments_delta t
  | "response.image_generation_call.partial_image" -> image_preview t
  | "response.image_generation_call.completed" -> image_finished t
  (* What these say arrives in the events above as well. *)
  | "response.generation_progress"
  | "response.image_generation_call.in_progress"
  | "response.image_generation_call.generating"
  | "response.content_part.added"
  | "response.content_part.done"
  | "response.function_call_arguments.done"
  | "response.reasoning_summary_part.added"
  | "response.reasoning_summary_part.done" -> Ok ()
  | event_type -> Ok (t.emit (SSEUnknownEventType { event_type; raw = t.raw }))
;;

let events_of_json
      ?on_model_json
      ?on_usage_json
      ?on_terminal
      state
      event_type
      raw
      json
  =
  let event =
    match event_type with
    | Some name when not (Api_common.string_is_blank name) -> name
    | Some _ | None -> Option.value (Frame.string "type" json) ~default:""
  in
  let events = ref [] in
  let emit event = events := event :: !events in
  read { state; emit; event; json; raw; on_model_json; on_usage_json; on_terminal }
  |> Result.iter_error emit;
  List.rev !events
;;

let responses_sse_to_events
      ?on_model_json
      ?on_usage_json
      ?on_terminal
      state
      event_type
      raw
  =
  (* The event that ends the stream came before this mark. *)
  if String.equal raw Openai_wire.openai_done_sentinel
  then [], None
  else (
    let read =
      events_of_json ?on_model_json ?on_usage_json ?on_terminal state event_type raw
    in
    match Json_util.decode_json_with read raw with
    | Ok events -> events, None
    | Error reason -> [ SSEParseFailed { raw; reason } ], None)
;;

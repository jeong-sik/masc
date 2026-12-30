open Result.Syntax
module Item = Runtime_codex_item
module Messages = Runtime_codex_messages
module Notification = Runtime_codex_notification
module Reasoning = Runtime_codex_reasoning
module Id_map = Map.Make (String)

type outcome =
  { text : string
  ; media_outputs : Runtime_codex_turn.media_output list
  ; usage : Runtime_codex_turn.turn_usage option
  ; model_context_window : int option
  }

(* What the turn has come to so far. *)
type t =
  { messages : Messages.t
  ; reasoning : Reasoning.t
  ; running_tools : Item.item_kind Id_map.t
  ; images : Runtime_codex_turn.media_output list  (** the newest first *)
  ; unnamed_images : int
  ; usage : Runtime_codex_turn.turn_usage option
  ; context_window : int option
  ; model_output_seen : bool
  }

let start =
  { messages = Messages.empty
  ; reasoning = Reasoning.empty
  ; running_tools = Id_map.empty
  ; images = []
  ; unnamed_images = 0
  ; usage = None
  ; context_window = None
  ; model_output_seen = false
  }
;;

type host =
  { model : string
  ; tool_effect_attempted : bool ref
  ; emit : Runtime_codex_turn.stream_event -> unit
  }

(* The end of the turn lists the images again. *)
let with_image host t (image : Runtime_codex_turn.media_output) =
  let same (seen : Runtime_codex_turn.media_output) =
    String.equal seen.item_id image.item_id
  in
  if List.exists same t.images
  then t
  else (
    host.emit (Runtime_codex_turn.Media_output image);
    { t with images = image :: t.images })
;;

let message_piece host t ~item_id delta =
  let+ messages = Messages.piece ~item_id delta t.messages in
  host.emit (Runtime_codex_turn.Text_delta { item_id; delta });
  { t with messages; model_output_seen = t.model_output_seen || delta <> "" }
;;

let reasoning_piece host t ~item_id ~part delta =
  let+ reasoning = Reasoning.piece ~item_id ~part delta t.reasoning in
  if not (String.equal delta "")
  then host.emit (Runtime_codex_turn.Thinking_delta { item_id; part; delta });
  { t with reasoning; model_output_seen = t.model_output_seen || delta <> "" }
;;

(* Progress is shown on a running tool of the kind that reports it. *)
let tool_progress host t ~(kind : Item.item_kind) ~item_id progress =
  Option.iter
    (fun item_id ->
       if Id_map.find_opt item_id t.running_tools = Some kind
       then host.emit (Runtime_codex_turn.Native_tool_progress { item_id; progress }))
    item_id
;;

let native_tool host (tool : Item.tool_item) event =
  Option.iter
    (fun observation ->
       host.tool_effect_attempted := true;
       host.emit (event observation))
    tool.observation
;;

let tool_started host t kind (tool : Item.tool_item) =
  native_tool host tool (fun observation -> Runtime_codex_turn.Native_tool_started observation);
  if Id_map.mem tool.call_id t.running_tools
  then t
  else { t with running_tools = Id_map.add tool.call_id kind t.running_tools }
;;

let tool_finished host t ((tool : Item.tool_item), completion) =
  native_tool host tool (fun observation ->
    Runtime_codex_turn.Native_tool_finished { observation; completion });
  { t with running_tools = Id_map.remove tool.call_id t.running_tools }
;;

let item_content host t (content : Notification.content) =
  match content with
  | No_content -> Ok t
  | Compaction ->
    host.emit Runtime_codex_turn.Compaction_observed;
    Ok t
  | Image image ->
    let unnamed_images, output = Item.number_image t.unnamed_images image in
    Ok (with_image host { t with unnamed_images } output)
  | Reasoning { item_id; parts } ->
    let+ reasoning, events = Reasoning.completed ~item_id parts t.reasoning in
    List.iter host.emit events;
    { t with reasoning; model_output_seen = t.model_output_seen || events <> [] }
  | Message message ->
    let+ messages, events = Messages.completed message t.messages in
    List.iter host.emit events;
    { t with messages; model_output_seen = t.model_output_seen || events <> [] }
;;

(* A frame is not one response. Codex core sends it after a response and
   again on a rate-limit update, a usage-limit refusal, a compaction or a
   retried request, carrying the unchanged [last] (rust-v0.156.1;
   measured 2026-09-25: 211 repeats in 11,815 Keeper frames). [total] is
   the thread's running count, so a repeat reports the same count and
   adds nothing to a spend resolved from it. That count is reported
   here, where it is read, so a turn that later fails still leaves what
   it spent. [usage] folds the turn's frames: the newest [last]
   for the turn result's context occupancy, [total] for its spend. *)
let usage host (turn : Notification.turn) t (frame : Runtime_codex_token_usage.t) =
  host.emit
    (Runtime_codex_turn.Usage_reported
       { thread_id = turn.thread_id
       ; turn_id = turn.turn_id
       ; model = host.model
       ; frame = frame.counted
       });
  let context_window =
    match frame.context_window with
    | Some _ as newest -> newest
    | None -> t.context_window
  in
  (* A frame before model output can replay spend from an interrupted turn.
     Record its counters, but require output before using a frame as an opening. *)
  let usage = Runtime_codex_turn.fold_turn_usage
      ~after_model_output:t.model_output_seen t.usage frame.counted in
  { t with usage = Some usage; context_window }
;;

(* An update this client cannot read is logged and does not fail the turn. *)
let usage_windows host = function
  | Ok { Runtime_provider_usage_window.windows = []; _ } -> ()
  | Ok report -> host.emit (Runtime_codex_turn.Usage_windows_reported report)
  | Error error ->
    Log.Runtime_agent.warn
      "Codex app-server rate-limit update not read: %s"
      (Runtime_provider_usage_window.decode_error_to_string error)
;;

(* An [Error] says how the progress breaks what the turn has come to. *)
let progress host turn t (progress : Notification.progress) =
  match progress with
  | Message_piece { item_id; delta } -> message_piece host t ~item_id delta
  | Reasoning_piece { item_id; part; delta } -> reasoning_piece host t ~item_id ~part delta
  | Command_output { item_id; byte_count } ->
    if byte_count > 0
    then
      tool_progress
        host
        t
        ~kind:Command_execution
        ~item_id
        (Runtime_native_tools.Output_observed { byte_count });
    Ok t
  | Mcp_message { item_id; message } ->
    tool_progress
      host
      t
      ~kind:Mcp_tool_call
      ~item_id
      (Runtime_native_tools.Message_reported { message });
    Ok t
  | Message_started { item_id; phase } ->
    Ok { t with messages = Messages.declare ~item_id phase t.messages }
  | Tool_started { kind; tool } -> Ok (tool_started host t kind tool)
  | Item_completed { content; tool } ->
    let+ t = item_content host t content in
    Option.fold tool ~none:t ~some:(tool_finished host t)
  | Usage frame -> Ok (usage host turn t frame)
  | Usage_windows report ->
    usage_windows host report;
    Ok t
;;

let response_emitted t = Messages.spoke t.messages || not (List.is_empty t.images)

(* With no reply, a turn that ran a MASC tool, completed an agent message,
   streamed visible text or made an image completes with empty text, and the
   Keeper's acceptance decides it. A turn with none of them carried no assistant
   message. *)
let completed host t ~stage ~tools_called ~messages ~images =
  let t = List.fold_left (with_image host) t images in
  let outcome text =
    Ok
      { text
      ; media_outputs = List.rev t.images
      ; usage = t.usage
      ; model_context_window = t.context_window
      }
  in
  match Messages.reply ~listed:messages t.messages with
  | Some text -> outcome text
  | None when tools_called || response_emitted t || not (List.is_empty messages) -> outcome ""
  | None -> Runtime_codex_error.protocol_error stage "completed turn has no assistant message"
;;

let ended host t ~stage ~tools_called : Notification.ending -> _ = function
  | Completed { messages; images } -> completed host t ~stage ~tools_called ~messages ~images
  | Failed failure ->
    Error
      (Runtime_codex_turn_failure.to_error
         ~tool_effect_attempted:!(host.tool_effect_attempted)
         ~response_emitted:(response_emitted t)
         failure)
  | Interrupted -> Error Runtime_codex_error.Turn_interrupted
;;

let follow io ~turn ~model ~tool_call_count ~tool_effect_attempted ~on_stream_event =
  let emit = Runtime_codex_turn.emit_stream_event on_stream_event in
  let host = { model; tool_effect_attempted; emit } in
  let rec next t =
    let* message = io.Runtime_codex_wire.receive () in
    match message with
    | Runtime_codex_wire.Notification { method_; params } -> notified t ~method_ params
    | Server_request { id; method_ = "mcpServer/elicitation/request"; params } ->
      let* () = Runtime_codex_elicitation.cancel io ~turn ~on_stream_event ~id params in
      next t
    | Server_request { id; method_; _ } ->
      Runtime_codex_wire.reject_server_request io id;
      Error (Runtime_codex_error.Unsupported_server_request method_)
    | Response _ | Response_error _ ->
      Runtime_codex_error.protocol_error "turn" "received an unsolicited JSON-RPC response"
  and notified t ~method_ params =
    let* notification = Notification.read turn ~method_ params in
    match notification with
    | Nothing_new -> next t
    | Progress reported ->
      (match progress host turn t reported with
       | Ok t -> next t
       | Error detail -> Runtime_codex_error.protocol_error method_ detail)
    | Ending ending -> ended host t ~stage:method_ ~tools_called:(!tool_call_count > 0) ending
  in
  next start
;;

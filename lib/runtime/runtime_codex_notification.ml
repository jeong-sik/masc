open Runtime_codex_error.Shared_json
open Result.Syntax
module Item = Runtime_codex_item

type turn =
  { thread_id : string
  ; turn_id : string
  }

type content =
  | Message of Item.agent_message
  | Reasoning of
      { item_id : string
      ; parts : (Runtime_codex_turn.reasoning_part * string) list
      }
  | Image of Item.image
  | Compaction
  | No_content

type progress =
  | Message_piece of
      { item_id : string option
      ; delta : string
      }
  | Reasoning_piece of
      { item_id : string
      ; part : Runtime_codex_turn.reasoning_part
      ; delta : string
      }
  | Command_output of
      { item_id : string option
      ; byte_count : int
      }
  | Mcp_message of
      { item_id : string option
      ; message : string
      }
  | Message_started of
      { item_id : string
      ; phase : Item.message_phase
      }
  | Tool_started of
      { kind : Item.item_kind
      ; tool : Item.tool_item
      }
  | Item_completed of
      { content : content
      ; tool : (Item.tool_item * Runtime_native_tools.completion) option
      }
  | Usage of Runtime_codex_token_usage.t
  | Usage_windows of
      ( Runtime_provider_usage_window.report
        , Runtime_provider_usage_window.decode_error )
        result

type ending =
  | Completed of
      { messages : Item.agent_message list
      ; images : Runtime_codex_turn.media_output list
      }
  | Failed of Runtime_codex_turn_failure.t
  | Interrupted

type t =
  | Progress of progress
  | Ending of ending
  | Nothing_new

let names turn ~stage fields =
  let* thread_id = required_string stage "threadId" fields in
  let+ turn_id = required_string stage "turnId" fields in
  String.equal thread_id turn.thread_id && String.equal turn_id turn.turn_id
;;

let fields_of_turn turn ~stage params =
  let* fields = assoc_at stage params in
  let* ours = names turn ~stage fields in
  if ours
  then Ok fields
  else
    Runtime_codex_error.protocol_error
      stage
      "notification identity does not match the active turn"
;;

(* A blank id names no item. Text may leave its message out (#28010); the
   progress of a tool cannot be shown without one. *)
let item_id fields =
  match List.assoc_opt "itemId" fields with
  | Some (`String item_id) when String.trim item_id <> "" -> Some item_id
  | Some _ | None -> None
;;

(* A piece is payload, and an empty or whitespace piece is ordinary in a
   streaming protocol. Requiring a non-empty one ended the turn with a protocol
   error, which put the official-client session into Recovery_required and made
   every later turn of that keeper fail until an operator resolved it by hand.
   Three such pieces accounted for 3,236 rejected turns across three Keepers in
   one retained log window (#27967). The ids are identifiers: a blank one is
   malformed. *)
let piece turn ~stage params =
  let* fields = fields_of_turn turn ~stage params in
  let+ delta = Runtime_codex_error.required_string_any stage "delta" fields in
  fields, delta
;;

let message_piece turn ~stage params =
  let+ fields, delta = piece turn ~stage params in
  Progress (Message_piece { item_id = item_id fields; delta })
;;

let reasoning_piece turn ~stage ~index part params =
  let* fields, delta = piece turn ~stage params in
  let* item_id = required_string stage "itemId" fields in
  let+ index = Runtime_codex_error.required_count stage index fields in
  Progress (Reasoning_piece { item_id; part = part index; delta })
;;

let command_output turn ~stage params =
  let+ fields, delta = piece turn ~stage params in
  Progress (Command_output { item_id = item_id fields; byte_count = String.length delta })
;;

let mcp_message turn ~stage params =
  let* fields = fields_of_turn turn ~stage params in
  let+ message = Runtime_codex_error.required_string_any stage "message" fields in
  Progress (Mcp_message { item_id = item_id fields; message })
;;

let item turn ~stage params =
  let* fields = fields_of_turn turn ~stage params in
  required_member stage "item" fields
;;

let started turn ~stage params =
  let* item = item turn ~stage params in
  let* kind = Item.item_kind_of_item ~stage item in
  let* tool = Item.tool_item_of_item ~stage item in
  let+ message = Item.agent_message_phase_of_item ~stage item in
  match tool, message with
  | Some tool, _ -> Progress (Tool_started { kind; tool })
  | None, Some (Some item_id, Some phase) -> Progress (Message_started { item_id; phase })
  | None, (Some (_, _) | None) -> Nothing_new
;;

let content ~stage (kind : Item.item_kind) item =
  match kind with
  | Compaction_item -> Ok Compaction
  | Reasoning_item ->
    let+ item_id, parts = Item.reasoning_of_item ~stage item in
    Reasoning { item_id; parts }
  | Image_generation_item ->
    (match Item.image_of_item item with
     | Some image -> Ok (Image image)
     | None -> Ok No_content)
  | Model_item ->
    let+ message = Item.agent_message_content_of_item ~stage item in
    Option.fold message ~none:No_content ~some:(fun message -> Message message)
  | Command_execution
  | File_change
  | Mcp_tool_call
  | Sleep
  | Dynamic_tool_item
  | Unclassified_item _ -> Ok No_content
;;

let completed turn ~stage params =
  let* item = item turn ~stage params in
  let* kind = Item.item_kind_of_item ~stage item in
  let* content = content ~stage kind item in
  (* A standalone image can arrive without a call id. Its position among
     images identifies the output, but cannot close a named native call. *)
  let* tool =
    match content, item with
    | Image _, `Assoc fields when not (List.mem_assoc "id" fields) -> Ok None
    | (Image _ | Message _ | Reasoning _ | Compaction | No_content), _ ->
      Item.tool_item_of_item ~stage item
  in
  let+ completion = Item.native_completion_of_item ~stage ~kind item in
  Progress
    (Item_completed { content; tool = Option.map (fun tool -> tool, completion) tool })
;;

(* A frame about another thread or turn is an observation of work nobody here
   is waiting on, so it changes nothing rather than ending the turn (#27967 is
   what a needless identity failure costs). A frame that is ours but malformed
   is a protocol error: these counts reach the usage ledger, and a half-read
   breakdown would be a number nobody sent. *)
let token_usage turn ~stage params =
  let* fields = assoc_at stage params in
  let* ours = names turn ~stage fields in
  if not ours
  then Ok Nothing_new
  else
    let* usage = required_member stage "tokenUsage" fields in
    let+ usage = Runtime_codex_token_usage.of_json ~stage usage in
    Progress (Usage usage)
;;

(* willRetry:true is a progress signal: the app-server itself is retrying
   upstream, so the turn is alive. Counting these and failing the turn at a
   cap, under one upstream degradation window, drove three keepers into
   Recovery_required twice in two hours. Codex owns its reconnects;
   willRetry:false carries the provider's terminal error. *)
let error params =
  let stage = "error notification" in
  let* fields = assoc_at stage params in
  let* will_retry = required_bool stage "willRetry" fields in
  if will_retry
  then Ok Nothing_new
  else
    let* error = required_member stage "error" fields in
    let* error = assoc_at stage error in
    let+ message = required_string stage "message" error in
    Ending (Failed (Runtime_codex_turn_failure.of_error ~message error))
;;

let completed_turn ~stage fields =
  let* items = required_member stage "items" fields in
  match items with
  | `List items ->
    let+ messages = Item.agent_messages_of_items ~stage items in
    Completed { messages; images = Item.images_of_items items }
  | _ -> Runtime_codex_error.protocol_error stage "turn items must be an array"
;;

let turn_ending turn ~stage params =
  let refuse detail = Runtime_codex_error.protocol_error stage detail in
  let* fields = assoc_at stage params in
  let* thread_id = required_string stage "threadId" fields in
  let* json = required_member stage "turn" fields in
  let* fields = assoc_at stage json in
  let* turn_id = required_string stage "id" fields in
  let* status = required_string stage "status" fields in
  if not (String.equal thread_id turn.thread_id)
  then refuse "terminal threadId does not match thread/start"
  else if not (String.equal turn_id turn.turn_id)
  then refuse "terminal turn id does not match turn/start"
  else (
    match status with
    | "completed" -> Result.map (fun ending -> Ending ending) (completed_turn ~stage fields)
    | "failed" -> Ok (Ending (Failed (Runtime_codex_turn_failure.of_turn fields)))
    | "interrupted" -> Ok (Ending Interrupted)
    | "inProgress" -> refuse "terminal notification carried inProgress status"
    | other -> refuse (Printf.sprintf "unknown turn status %S" other))
;;

let usage_windows params =
  Progress
    (Usage_windows (Runtime_provider_usage_window.decode_codex_rate_limits_updated params))
;;

let read turn ~method_ params =
  let stage = method_ in
  match method_ with
  | "item/agentMessage/delta" -> message_piece turn ~stage params
  | "item/reasoning/summaryTextDelta" ->
    let part index = Runtime_codex_turn.Summary index in
    reasoning_piece turn ~stage ~index:"summaryIndex" part params
  | "item/reasoning/textDelta" ->
    let part index = Runtime_codex_turn.Content index in
    reasoning_piece turn ~stage ~index:"contentIndex" part params
  | "item/commandExecution/outputDelta" -> command_output turn ~stage params
  | "item/mcpToolCall/progress" -> mcp_message turn ~stage params
  | "item/plan/delta" | "item/fileChange/outputDelta" ->
    Result.map (fun _ -> Nothing_new) (piece turn ~stage params)
  | "item/started" -> started turn ~stage params
  | "item/completed" -> completed turn ~stage params
  | "thread/tokenUsage/updated" -> token_usage turn ~stage params
  | "account/rateLimits/updated" -> Ok (usage_windows params)
  | "error" -> error params
  | "turn/completed" -> turn_ending turn ~stage params
  | _ -> Ok Nothing_new
;;

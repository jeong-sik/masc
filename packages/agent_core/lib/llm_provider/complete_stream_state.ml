(** Pure stream assembly state machine. *)

open Result.Syntax

module Blocks = Map.Make (Int)
module Indices = Set.Make (Int)

let max_accumulated_stream_bytes = 32 * 1024 * 1024

type message_start =
  { id : string
  ; model : string
  ; start_usage : Types.api_usage option
  }

(* Content is taken only before the stop reason. Usage may still follow it,
   until the message stops. *)
type progress =
  | Accepting_content
  | Stop_reason_seen of Types.stop_reason
  | Message_stopped of Types.stop_reason option

type response_output =
  { groups : (Types.Response_replay.kind * int list) list
  ; incomplete_calls : Indices.t
  }

type t =
  { start : message_start option
  ; usage : Types.delta_usage option
  ; progress : progress
  ; cut_short : bool (** The provider said the answer is incomplete. *)
  ; failure : Types.stream_error option
  ; blocks : Stream_block.t Blocks.t
  ; inline_content_carrier : (string * int list) option
  ; response_output_items : response_output option
  ; accumulated_bytes : int
  }

type receipt =
  | Completed of Types.api_response
  | Failed of Types.stream_error

let empty =
  { start = None
  ; usage = None
  ; progress = Accepting_content
  ; cut_short = false
  ; failure = None
  ; blocks = Blocks.empty
  ; inline_content_carrier = None
  ; response_output_items = None
  ; accumulated_bytes = 0
  }
;;

let accumulated_bytes state = state.accumulated_bytes
let has_failed state = Option.is_some state.failure
let failure state = state.failure

let message_stopped state =
  match state.progress with
  | Message_stopped _ -> true
  | Accepting_content | Stop_reason_seen _ -> false
;;

let is_tool_use_at state index =
  Option.fold ~none:false ~some:Stream_block.is_tool_use (Blocks.find_opt index state.blocks)
;;

let parse_failed reason = Types.Stream_parse_failed { reason; raw = "" }

(* Delta counters are wire-cumulative running totals (#28903): a reported
   field replaces the seeded value, an unreported field keeps it. Nothing is
   ever added — addition double-counts whenever the final delta repeats a
   counter the start event already carried. *)
let overlay_delta_usage (current : Types.delta_usage option) (delta : Types.delta_usage)
  : Types.delta_usage option
  =
  match current with
  | None ->
    if { delta with cache_snapshot = false } = Types.empty_delta_usage
    then None
    else Some delta
  | Some previous ->
    let latest reported previous =
      match reported with
      | Some _ -> reported
      | None -> previous
    in
    (* A resolved snapshot can withdraw an earlier reading. Sparse provider
       updates still keep every field the packet omitted. *)
    let latest_cache reported previous =
      if delta.cache_snapshot then reported else latest reported previous
    in
    Some
      { input_tokens =
          (if delta.input_snapshot then delta.input_tokens
           else latest delta.input_tokens previous.input_tokens)
      ; input_snapshot = delta.input_snapshot || previous.input_snapshot
      ; output_tokens =
          (if delta.output_snapshot then delta.output_tokens
           else latest delta.output_tokens previous.output_tokens)
      ; output_snapshot = delta.output_snapshot || previous.output_snapshot
      ; cache_snapshot = delta.cache_snapshot || previous.cache_snapshot
      ; cache_creation_input_tokens =
          latest_cache
            delta.cache_creation_input_tokens
            previous.cache_creation_input_tokens
      ; cache_read_input_tokens =
          latest_cache delta.cache_read_input_tokens previous.cache_read_input_tokens
      ; cost_usd = latest delta.cost_usd previous.cost_usd
      ; reasoning_tokens = latest delta.reasoning_tokens previous.reasoning_tokens
      ; cache_write_lifetime =
          latest_cache delta.cache_write_lifetime previous.cache_write_lifetime
      ; cache_write_breakdown =
          latest_cache delta.cache_write_breakdown previous.cache_write_breakdown
      ; gateway_spend = latest delta.gateway_spend previous.gateway_spend
      }
;;

(* {1 One event}

   Each function below takes the state before one event and gives the state
   after it, or the reason the event is refused. *)

let still_accepting state ~otherwise =
  match state.progress with
  | Accepting_content -> Ok ()
  | Stop_reason_seen _ | Message_stopped _ -> Error otherwise
;;

let charge state bytes =
  let total = Json_util.saturating_add_non_negative state.accumulated_bytes bytes in
  if total > max_accumulated_stream_bytes
  then
    Error
      (Printf.sprintf
         "stream_accumulated_bytes_exceeded:%d>%d"
         total
         max_accumulated_stream_bytes)
  else Ok { state with accumulated_bytes = total }
;;

let with_block state index block =
  { state with blocks = Blocks.add index block state.blocks }
;;

let close_all_blocks state =
  { state with blocks = Blocks.map Stream_block.close state.blocks }
;;

(* A replayed prelude must not restart delivery or reset a newer delta. *)
let replays_start state start =
  match state.progress with
  | Accepting_content -> state.start = Some start
  | Stop_reason_seen _ | Message_stopped _ -> false
;;

let start_message state start =
  let* () = still_accepting state ~otherwise:"message_start_after_terminal" in
  if Option.is_some state.start || not (Blocks.is_empty state.blocks)
  then Error "message_start_conflict"
  else
    let+ state =
      charge state (Stream_event_bytes.message_start ~id:start.id ~model:start.model)
    in
    let usage =
      match start.start_usage with
      | None -> state.usage
      | Some usage -> Some (Types.delta_usage_of_api_usage usage)
    in
    { state with start = Some start; usage }
;;

let start_block state ~index ~content_type ~tool_id ~tool_name =
  let* () = still_accepting state ~otherwise:"content_block_start_after_terminal" in
  let* announced = Stream_block.start ~index ~content_type ~tool_id ~tool_name in
  match Blocks.find_opt index state.blocks with
  | Some block ->
    let+ () = Stream_block.announced_again ~index block announced in
    state
  | None ->
    let+ state =
      charge state (Stream_event_bytes.block_start ~content_type ~tool_id ~tool_name)
    in
    with_block state index announced
;;

(* Also gives the delta consumers are to see; [None] when it brought nothing
   new. *)
let add_delta state ~index delta =
  let* () = still_accepting state ~otherwise:"content_block_delta_after_terminal" in
  let* block =
    match Blocks.find_opt index state.blocks with
    | Some block -> Ok block
    | None -> Error (Printf.sprintf "content_block_delta_without_start:index:%d" index)
  in
  let* added = Stream_block.add ~index block delta in
  match added with
  | None -> Ok (state, None)
  | Some (block, delta) ->
    let+ state =
      charge state (Stream_event_bytes.delta ~limit:max_accumulated_stream_bytes delta)
    in
    with_block state index block, Some delta
;;

let stop_block state ~index =
  match state.progress with
  | Message_stopped _ -> Error "content_block_stop_after_message_stop"
  | Accepting_content | Stop_reason_seen _ ->
    Ok
      { state with
        blocks = Blocks.update index (Option.map Stream_block.close) state.blocks
      }
;;

let take_inline_content state ~raw_content ~block_indices =
  let* () = still_accepting state ~otherwise:"inline_content_replay:after_terminal" in
  let carrier = raw_content, block_indices in
  match state.inline_content_carrier with
  | Some held when held = carrier -> Ok state
  | Some _ -> Error "inline_content_replay:conflicting_carrier"
  | None ->
    let+ state =
      charge state (Stream_event_bytes.inline_content ~raw_content ~block_indices)
    in
    { state with inline_content_carrier = Some carrier }
;;

(* Keep even the dropped indices in the grouping for byte accounting and
   duplicate detection. Only a tool block can be withdrawn this way. *)
let response_output state items =
  let rec collect groups incomplete_calls = function
    | [] -> Ok { groups = List.rev groups; incomplete_calls }
    | Types.Replay_item (kind, indices) :: rest ->
      collect ((kind, indices) :: groups) incomplete_calls rest
    | Types.Incomplete_function_call index :: rest ->
      if is_tool_use_at state index
      then
        collect
          ((Types.Response_replay.Function_call, [ index ]) :: groups)
          (Indices.add index incomplete_calls)
          rest
      else Error "responses_replay:invalid_block_identity"
  in
  collect [] Indices.empty items
;;

let take_output_items state items =
  let* () = still_accepting state ~otherwise:"responses_output_items_after_terminal" in
  let* output = response_output state items in
  match state.response_output_items with
  | Some held when held = output -> Ok state
  | Some _ -> Error "conflicting_responses_output_items"
  | None ->
    let+ state = charge state (Stream_event_bytes.output_items output.groups) in
    { state with response_output_items = Some output }
;;

let take_message_delta state ~stop_reason ~usage =
  let usage =
    match usage with
    | None -> state.usage
    | Some delta -> overlay_delta_usage state.usage delta
  in
  match state.progress, stop_reason with
  | Message_stopped _, _ -> Error "message_delta_after_message_stop"
  | (Accepting_content | Stop_reason_seen _), None -> Ok { state with usage }
  | Accepting_content, Some stop_reason ->
    Ok { (close_all_blocks state) with usage; progress = Stop_reason_seen stop_reason }
  | Stop_reason_seen seen, Some stop_reason ->
    if seen = stop_reason
    then Ok { state with usage }
    else Error "stop_reason_conflict"
;;

let stop_message state =
  let stopped stop_reason =
    { (close_all_blocks state) with progress = Message_stopped stop_reason }
  in
  match state.progress with
  | Message_stopped _ -> state
  | Accepting_content -> stopped None
  | Stop_reason_seen stop_reason -> stopped (Some stop_reason)
;;

(* The next state and the event consumers are to see, which is [None] when the
   event says nothing new. *)
let apply state (event : Types.sse_event) =
  let shown = function
    | Ok state -> Ok (state, Some event)
    | Error reason -> Error (parse_failed reason)
  in
  match event with
  | MessageStart { id; model; usage } ->
    let start = { id; model; start_usage = usage } in
    if replays_start state start then Ok (state, None) else shown (start_message state start)
  | ContentBlockStart { index; content_type; tool_id; tool_name } ->
    shown (start_block state ~index ~content_type ~tool_id ~tool_name)
  | ContentBlockDelta { index; delta } ->
    (match add_delta state ~index delta with
     | Ok (state, None) -> Ok (state, None)
     | Ok (state, Some delta) ->
       Ok (state, Some (Types.ContentBlockDelta { index; delta }))
     | Error reason -> Error (parse_failed reason))
  | ContentBlockStop { index } -> shown (stop_block state ~index)
  | InlineContentReplay { raw_content; block_indices } ->
    shown (take_inline_content state ~raw_content ~block_indices)
  | ResponsesOutputItems groups -> shown (take_output_items state groups)
  | MessageDelta { stop_reason; usage } ->
    shown (take_message_delta state ~stop_reason ~usage)
  | StreamIncomplete { reason = _ } -> shown (Ok { state with cut_short = true })
  | MessageStop -> shown (Ok (stop_message state))
  | PromptProgress _ | Ping | Connected | Timeout _ -> shown (Ok state)
  | SSEError { message; error_type; provider_status; report; raw } ->
    Error (Types.Stream_provider_error { message; error_type; provider_status; report; raw })
  | NDJSONError { message; error_type; raw } ->
    Error
      (Types.Stream_provider_error
         { message
         ; error_type
         ; provider_status = None
         ; report = Types.Provider_stated
         ; raw
         })
  | SSEParseFailed { raw; reason } -> Error (Types.Stream_parse_failed { reason; raw })
  | SSEUndeclaredReasoningMember { declared; member; raw } ->
    (* The attempt fails as a parse failure does: the HTTP error, its
       terminal label and the lane's next candidate stay what they were.
       Only the live event keeps the typed member pair. *)
    let reason = Types.undeclared_reasoning_member_reason ~declared ~member in
    Error (Types.Stream_parse_failed { reason; raw })
  | NDJSONParseFailed { raw; reason } ->
    Error (Types.Stream_ndjson_parse_failed { reason; raw })
  | SSEUnknownEventType { event_type; raw } ->
    Error (Types.Stream_unknown_event { event_type; raw })
  | SSEUnsupportedPart { provider_kind; part; raw } ->
    Error (Types.Stream_unsupported_part { provider_kind; part; raw })
  | SSEUnsupportedResponse { provider_kind; response; raw } ->
    Error (Types.Stream_unsupported_response { provider_kind; response; raw })
;;

let transition_with_resolution state event =
  if has_failed state
  then state, Types.Stream_event_suppressed
  else
    match apply state event with
    | Ok (state, Some event) -> state, Types.Stream_event_accepted event
    | Ok (state, None) -> state, Types.Stream_event_suppressed
    | Error failure ->
      { state with failure = Some failure }, Types.Stream_event_rejected failure
;;

let transition state event = fst (transition_with_resolution state event)

(* {1 The finished answer} *)

type answer =
  { content : (int * Types.content_block) list
        (** What each block became, by its index on the wire. *)
  ; unreadable_tool_uses : Types.unreadable_tool_use list
  ; tool_calls : int (** Kept calls, readable or not. *)
  }

(* Responses assigns output positions independently of the order in which
   blocks open. Take each named block once, before parsing arguments assigns
   a tool ordinal. Unnamed blocks are allowed only if they produce nothing. *)
let blocks_in_output_order state =
  match state.response_output_items with
  | None -> Ok (Blocks.bindings state.blocks, Blocks.empty)
  | Some { groups; _ } ->
    let rec take ordered remaining = function
      | [] -> Ok (List.rev_append ordered (Blocks.bindings remaining), remaining)
      | index :: rest ->
        (match Blocks.find_opt index remaining with
         | None -> Error "responses_replay:invalid_block_identity"
         | Some block ->
           take ((index, block) :: ordered) (Blocks.remove index remaining) rest)
    in
    take [] state.blocks (List.concat_map snd groups)
;;

let read_blocks state stop_reason =
  let* blocks, unnamed = blocks_in_output_order state in
  let incomplete_calls =
    match state.response_output_items with
    | None -> Indices.empty
    | Some output -> output.incomplete_calls
  in
  let whole index =
    not (state.cut_short || stop_reason = Types.MaxTokens || Indices.mem index incomplete_calls)
  in
  let rec read answer = function
    | [] ->
      Ok
        { answer with
          content = List.rev answer.content
        ; unreadable_tool_uses = List.rev answer.unreadable_tool_uses
        }
    | (index, block) :: rest ->
      let* content =
        Stream_block.content
          ~index
          ~tool_calls_are_whole:(whole index)
          ~tool_use_ordinal:answer.tool_calls
          block
      in
      (match content with
       | None -> read answer rest
       | Some _ when Blocks.mem index unnamed -> Error "responses_replay:uncovered_content"
       | Some (Stream_block.Block item) ->
         read { answer with content = (index, item) :: answer.content } rest
       | Some (Stream_block.Tool_call { id; name; input }) ->
         read
           { answer with
             content = (index, Types.ToolUse { id; name; input }) :: answer.content
           ; tool_calls = answer.tool_calls + 1
           }
           rest
       | Some (Stream_block.Unreadable_tool_call call) ->
         read
           { answer with
             unreadable_tool_uses = call :: answer.unreadable_tool_uses
           ; tool_calls = answer.tool_calls + 1
           }
           rest)
  in
  read { content = []; unreadable_tool_uses = []; tool_calls = 0 } blocks
;;

(* The answer is already ordered. A dropped or unreadable call occupies no
   position in the replay, even when the agent has to answer it separately. *)
let group_content state content =
  match state.response_output_items with
  | None -> Ok (List.map snd content, None)
  | Some { groups; _ } ->
    let kept = Indices.of_list (List.map fst content) in
    let group_of ((kind : Types.Response_replay.kind), indices) =
      let content_count =
        List.fold_left
          (fun count index -> if Indices.mem index kept then count + 1 else count)
          0
          indices
      in
      match kind, content_count with
      | (Reasoning | Function_call | Image_generation), 0 -> None
      | (Message _ | Reasoning | Function_call | Image_generation), _ ->
        Some { Types.Response_replay.kind; content_count }
    in
    let content = List.map snd content in
    let+ replay = Types.Response_replay.make ~content (List.filter_map group_of groups) in
    content, Some replay
;;

(* The carrier names blocks by their index on the wire; the replay names them
   by their position in the finished content. *)
let positions_in content indices =
  let positions =
    Blocks.of_list (List.mapi (fun position (index, _) -> index, position) content)
  in
  let rec find found = function
    | [] -> Ok (List.rev found)
    | index :: rest ->
      (match Blocks.find_opt index positions with
       | Some position -> find (position :: found) rest
       | None -> Error "inline_content_replay:missing_block_identity")
  in
  find [] indices
;;

let inline_content_replay state answer ~content ~response_replay =
  match state.inline_content_carrier, response_replay with
  | None, _ -> Ok None
  | Some _, Some _ -> Error "inline_content_replay:incompatible_output_items"
  | Some (raw_content, block_indices), None ->
    let* block_indices = positions_in answer.content block_indices in
    let+ replay =
      Types.Inline_content_replay.make ~content ~raw_content ~block_indices
    in
    Some replay
;;

(* Terminal api_usage still has integer counters. Keep that existing partial
   report limitation at this boundary rather than seeding the stream with a
   fabricated measurement. The optional-counter API migration must remove it. *)
let input_withdrawn (usage : Types.delta_usage) =
  usage.input_snapshot && Option.is_none usage.input_tokens
;;

let terminal_usage (usage : Types.delta_usage) : Types.api_usage option =
  if input_withdrawn usage || (usage.output_snapshot && Option.is_none usage.output_tokens)
  then None
  else Some
      { input_tokens = Option.value usage.input_tokens ~default:0
      ; output_tokens = Option.value usage.output_tokens ~default:0
      ; cache_creation_input_tokens = Option.value usage.cache_creation_input_tokens ~default:0
      ; cache_read_input_tokens = Option.value usage.cache_read_input_tokens ~default:0
      ; cost_usd = usage.cost_usd
      }
;;

let telemetry state ~model ~response_replay ~inline_content_replay =
  let usage = Option.value state.usage ~default:Types.empty_delta_usage in
  (* Each snapshot flag says whether its counter may be withdrawn.
     Neither means both counts were observed. Preserve omissions
     before [terminal_usage] projects sparse fields onto integer counters. *)
  let reported_token_usage =
    Option.map
      (fun (delta : Types.delta_usage) ->
        { Types.reported_input_tokens = delta.input_tokens
        ; reported_output_tokens = delta.output_tokens })
      state.usage
  in
  { Types.default_inference_telemetry with
    reported_token_usage
  ; invalid_cache_partition = input_withdrawn usage
  ; response_replay
  ; inline_content_replay
  ; reasoning_tokens = usage.reasoning_tokens
  ; cache_write_lifetime = usage.cache_write_lifetime
  ; cache_write_breakdown = usage.cache_write_breakdown
  ; reported_gateway_spend = usage.gateway_spend
  }
  |> Option.some
  |> Types.with_reported_model ~model
  |> Option.some
  |> Types.with_reported_cache_usage
       ~cache_creation_input_tokens:usage.cache_creation_input_tokens
       ~cache_read_input_tokens:usage.cache_read_input_tokens
;;

let complete state stop_reason =
  let* answer = read_blocks state stop_reason in
  let* content, response_replay = group_content state answer.content in
  let+ inline_content_replay =
    inline_content_replay state answer ~content ~response_replay
  in
  let id, model =
    match state.start with
    | Some start -> start.id, start.model
    | None -> "", ""
  in
  { Types.id
  ; model
  ; stop_reason =
      (* An unreadable call is still a tool call the model made: a turn whose
         only calls are unreadable keeps its tool stop, so the agent answers
         the model about them instead of ending the turn. *)
      Stop_reason_wire.reconcile stop_reason ~has_tool_blocks:(answer.tool_calls > 0)
  ; content
  ; unreadable_tool_uses = answer.unreadable_tool_uses
  ; usage = Option.bind state.usage terminal_usage
  ; telemetry = Some (telemetry state ~model ~response_replay ~inline_content_replay)
  }
;;

let finalize state =
  let incomplete reason = Failed (Types.Stream_incomplete { reason }) in
  match state.failure, state.progress with
  | Some failure, _ -> Failed failure
  | None, Accepting_content -> incomplete "stream_terminated_without_stop_reason"
  | None, Message_stopped None -> incomplete "stream_terminal_without_stop_reason"
  | None, (Stop_reason_seen stop_reason | Message_stopped (Some stop_reason)) ->
    (match complete state stop_reason with
     | Ok response -> Completed response
     | Error reason -> Failed (parse_failed reason))
;;

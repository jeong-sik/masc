(* See [keeper_chat_agent_core_stream_bridge.mli]. *)

module Content = Keeper_chat_bridge_content
module Events = Keeper_chat_events
module Failure = Keeper_chat_bridge_failure
module Media = Keeper_chat_bridge_media
module Phase = Keeper_stream_phase
module State = Keeper_chat_bridge_state
module Tools = Keeper_chat_bridge_tools

type state = State.t

type translated_event = State.step =
  { bridge_state : state
  ; chat_events : Events.keeper_chat_event list
  }

let empty_state ?(generation = 0) () = State.empty ~generation

let record_tool_result (t : state) occurrence : state =
  { t with tools_with_result = occurrence :: t.tools_with_result }
;;

let start_runtime_attempt ?runtime_id ?attempt_index
    ~(previous_scope : Events.runtime_attempt_scope_disposition) t =
  let left =
    match previous_scope with
    | Preserve_previous_scope -> State.silent t
    | Abandon_previous_scope -> Failure.abandon t
  in
  State.says
    (State.next_attempt left.bridge_state)
    (left.chat_events
     @ [ Events.Agent_core_runtime_attempt_started { runtime_id; attempt_index } ])
;;

let fail_stream = Failure.fail_stream

let progress_native_tool ~redact_text ~stream_scope ~block_index ~tool_call_id progress t =
  Tools.progress t ~redact_text ~scope:stream_scope ~index:block_index ~tool_call_id
    progress
;;

let finish_native_tool ~redact_text ~stream_scope ~block_index ~tool_call_id completion t =
  Tools.finish t ~redact_text ~scope:stream_scope ~index:block_index ~tool_call_id
    completion
;;

let terminal_message_had_text (t : state) =
  if t.response.message_open
  then t.response.message_has_text
  else (
    match t.last_message with
    | Some { had_text; _ } -> had_text
    | None -> false)
;;

let terminal_text_scope (t : state) =
  if t.response.message_open
  then if t.response.message_has_text then t.response.scope else None
  else (
    match t.last_message, t.response.scope with
    | Some { scope; had_text = true }, Some current when Int.equal scope current ->
      Some scope
    | (Some _ | None), (Some _ | None) -> None)
;;

let stream_start_is_tool ~index ~content_type ~tool_id ~tool_name =
  Agent_core.Llm_provider.Streaming.sse_event_is_deliverable_progress_signal
    (Agent_core.Types.ContentBlockStart { index; content_type; tool_id; tool_name })
;;

(* ------------------------------------------------------------------ *)
(* Which events of a response are read *)

(* What an event does to the content blocks. *)
type target =
  | Adds of
      { index : int
      ; channel : Events.model_content_channel option
      }
  | Stops of { index : int }
  | No_block

let target (evt : Agent_core.Types.sse_event) =
  match evt with
  | ContentBlockStart { index; content_type; _ } ->
    Adds { index; channel = Content.declared_channel content_type }
  | ContentBlockDelta { index; delta } ->
    Adds { index; channel = Content.delta_channel delta }
  | ContentBlockStop { index } -> Stops { index }
  | MessageStart _
  | MessageDelta _
  | MessageStop
  | InlineContentReplay _
  | ResponsesOutputItems _
  | PromptProgress _
  | Ping
  | Connected
  | Timeout _
  | StreamIncomplete _
  | SSEError _
  | NDJSONError _
  | SSEParseFailed _
  | SSEUndeclaredReasoningMember _
  | NDJSONParseFailed _
  | SSEUnknownEventType _
  | SSEUnsupportedPart _
  | SSEUnsupportedResponse _ -> No_block
;;

type admission =
  | Read
  | Dropped
  | Refused of
      { kind : Events.stream_protocol_error_kind
      ; reason : string
      }

let admit (t : state) ~scope target =
  let on_quarantined_call index =
    State.is_quarantined t (State.occurrence_at t ~scope index)
  in
  (* The first error of a call stands, and its later events are dropped. Once
     the message is terminal, content for a call that is quarantined is one
     more contradiction for the calls that are not. *)
  let unless_quarantined index ~accepted next =
    let quarantined = on_quarantined_call index in
    if quarantined && List.is_empty (State.tools_in_scope t)
    then Dropped
    else if not accepted
    then
      Refused
        { kind = Stream_event_after_terminal
        ; reason = "content event arrived after the provider content became terminal"
        }
    else if quarantined
    then Dropped
    else next ()
  in
  match t.response.disposition, target with
  | Poisoned, (Adds _ | Stops _ | No_block) -> Dropped
  | (Live | Cut), No_block -> Read
  | (Live | Cut), Stops { index } ->
    unless_quarantined index
      ~accepted:(Phase.admits_trailing_events t.response.phase)
      (fun () -> Read)
  | (Live | Cut), Adds { index; channel } ->
    unless_quarantined index
      ~accepted:
        (Phase.admits_new_content t.response.phase && not (Content.has_ended t index))
      (fun () ->
         if Content.conflicts t ~index ~channel
         then
           Refused
             { kind = Sse_parse_failed
             ; reason = "content delta or header conflicts with the declared block channel"
             }
         else Read)
;;

(* ------------------------------------------------------------------ *)
(* Reading an event *)

(* What stays the same while one event is read. *)
type reader =
  { redact_text : string -> string
  ; base_dir : string
  ; scope : int
  }

let after event (step : translated_event) =
  { step with chat_events = event :: step.chat_events }
;;

(* What a block owes when it closes. The provider's stop closes one block, and
   the end of the message closes those that were left open. *)
let close_block { redact_text; base_dir; scope } (t : state) ~index (block : State.block) =
  match block with
  | Tool ({ occurrence; tool_call_id; _ } as tool) ->
    State.says (State.finish_tool t index tool)
      [ Tool_call_end { occurrence; tool_call_id } ]
  | Non_tool (Media media) ->
    State.says
      (State.set_block t index (Non_tool (Content None)))
      [ Media.store ~redact_text ~base_dir ~index
          ~response:(State.response_id t ~scope) media
      ]
  | Non_tool (Content _) -> Content.end_block t ~scope ~index
  | Native_tool _ | Ended_native_tool _ | Broken_tool _ | Non_tool Broken_media ->
    State.silent t
;;

let close_open_blocks reader (t : state) =
  State.Blocks.fold
    (fun index block { bridge_state; chat_events } ->
       let closed = close_block reader bridge_state ~index block in
       { closed with chat_events = chat_events @ closed.chat_events })
    t.response.blocks (State.silent t)
;;

let block_stop reader t ~index =
  after
    (Agent_core_content_block_stop { index })
    (match State.block_at t index with
     | None -> State.silent t
     | Some (Native_tool tool) ->
       State.says
         (State.set_block t index (Ended_native_tool tool))
         [ Native_tool_end (tool, Runtime_native_tools.end_observed) ]
     | Some (Broken_tool call) ->
       State.says t
         [ State.call_error t call ~index
             ~reason:"content block stop arrived for invalid tool block"
             Tool_stop_without_start
         ]
     | Some ((Tool _ | Ended_native_tool _ | Non_tool _) as block) ->
       close_block reader t ~index block)
;;

let block_start { scope; _ } t ~index ~content_type ~tool_id ~tool_name =
  after
    (Agent_core_content_block_start
       { index; content_type; tool_call_id = tool_id; tool_call_name = tool_name })
    (if stream_start_is_tool ~index ~content_type ~tool_id ~tool_name
     then Tools.start t ~scope ~index ~tool_id ~tool_name
     else Tools.non_tool_start t ~scope ~index ~content_type ~tool_id ~tool_name)
;;

let block_delta { redact_text; scope; _ } t ~index (delta : Agent_core.Types.content_delta) =
  match delta with
  | TextDelta text -> Content.text t ~redact_text ~scope ~index text
  | TextSnapshot _ ->
    Failure.poison t ~kind:Sse_parse_failed
      ~reason:
        (Printf.sprintf
           "unresolved text snapshot crossed the canonical stream boundary at index %d"
           index)
  | ThinkingDelta text ->
    Content.thinking t ~redact_text ~scope ~index ~delta:"thinking" text
  | ThinkingSnapshot text -> Content.thinking_snapshot t ~redact_text ~scope ~index text
  | ReasoningDetailsDelta { reasoning_content; details } ->
    (* MiniMax split-reasoning stream (#2347): a reader sees it like other
       provider reasoning. AGENT_CORE owns the typed text projection. *)
    Content.thinking t ~redact_text ~scope ~index ~delta:"reasoning-details"
      (Agent_core.Types.reasoning_details_text ~reasoning_content ~details)
  | RedactedThinkingSnapshot _ ->
    (* Canonical history owns the opaque carrier. There is no new visible text
       or signature to publish on the chat surface. *)
    Content.opaque_reasoning t ~scope ~index ~delta:"redacted-thinking-snapshot" []
  | ThinkingSignatureDelta signature ->
    Content.opaque_reasoning t ~scope ~index ~delta:"thinking-signature"
      [ Agent_core_thinking_signature_delta
          { index; signature_bytes = String.length signature }
      ]
  | MediaDelta { media_type; source } -> Media.delta t ~scope ~index ~media_type source
  | InputJsonDelta args -> Tools.arguments t ~redact_text ~scope ~index (Fragment args)
  | InputJsonSnapshot args -> Tools.arguments t ~redact_text ~scope ~index (Whole args)
;;

let message_start { scope; _ } (t : state) (prelude : State.prelude) =
  if not (Phase.admits_new_content t.response.phase)
  then
    Failure.poison t ~kind:Stream_event_after_terminal
      ~reason:"MessageStart arrived after the provider message became terminal"
  else (
    match t.response.prelude with
    | None ->
      State.says
        { t with
          response =
            { t.response with
              prelude = Some prelude
            ; message_open = true
            ; message_has_text = false
            }
        }
        [ Agent_core_stream_message_start
            { content_generation = t.generation
            ; stream_scope = scope
            ; provider_message_id = prelude.id
            ; model = prelude.model
            ; usage = prelude.usage
            }
        ]
    | Some current when current = prelude ->
      (* This is a replay in the same still-open producer scope, not a new
         response. Normalize it here, where scope authority is available;
         downstream readers must not guess from reusable provider ids. *)
      State.silent t
    | Some _ ->
      (* A rejected prelude cannot announce a new response before its
         protocol error. Retain the existing response and diagnose failure. *)
      Failure.poison t ~kind:Tool_message_start_conflict
        ~reason:"conflicting MessageStart invalidated the provider stream scope")
;;

let message_delta reader (t : state) ~stop_reason ~usage =
  let delta : Events.keeper_chat_event =
    Agent_core_stream_message_delta
      { content_generation = t.generation
      ; stream_scope = reader.scope
      ; stop_reason
      ; usage
      }
  in
  match Phase.on_stop_reason t.response.phase stop_reason with
  | Stop_reason_unchanged -> State.says t [ delta ]
  | Stop_reason_conflict ->
    Failure.poison t ~kind:Stream_event_after_terminal
      ~reason:"MessageDelta conflicted with the frozen terminal state"
  | Stop_reason_first stop_reason ->
    (* A call without a result keeps its row only when this stop starts it. *)
    let cut =
      if
        Tool_dispatch_laws.keeps_tool_row false
          (Agent_core.Llm_provider.Stop_reason_wire.scope_end_of_stop_reason stop_reason)
      then State.silent t
      else
        Failure.cut t
          ~reason:
            ("provider_"
             ^ Agent_core.Llm_provider.Types.stop_reason_to_metric_label stop_reason)
    in
    let { bridge_state = t; chat_events = closed } =
      close_open_blocks reader cut.bridge_state
    in
    State.says
      { t with response = { t.response with phase = Stop_reason_seen stop_reason } }
      ((delta :: cut.chat_events) @ closed)
;;

let message_stop reader (t : state) =
  let stopped : Events.keeper_chat_event =
    Agent_core_stream_message_stop (State.response_id t ~scope:reader.scope)
  in
  match Phase.on_message_stop t.response.phase with
  | Message_stop_replayed -> State.says t [ stopped ]
  | Message_stop_without_reason | Message_stop_after_reason ->
    let had_text = t.response.message_has_text in
    let { bridge_state = t; chat_events = closed } = close_open_blocks reader t in
    State.says
      { t with
        response =
          { t.response with
            phase = Message_stopped
          ; message_open = false
          ; message_has_text = false
          }
      ; last_message = Some { scope = reader.scope; had_text }
      }
      (closed @ [ stopped ])
;;

(* A provider failure ends one runtime attempt. The turn driver decides whether
   another lane candidate runs, and the turn's Completion path is the only
   publisher of a terminal event. Each failure stays visible as its typed
   protocol error. *)
let provider_failure ?event_type ?raw t ~reason kind =
  Failure.poison t ~kind ~reason
    ~diagnostic:
      (State.protocol_error ?event_type ~reason
         ?raw_bytes:(Option.map String.length raw)
         kind)
;;

let unsupported ~redact_text provider_kind what name =
  redact_text
    (Printf.sprintf "%s.%s.%s"
       (Agent_core.Llm_provider.Provider_kind.to_string provider_kind)
       what
       name)
;;

let read reader ~before t (evt : Agent_core.Types.sse_event) =
  let { redact_text; scope; _ } = reader in
  match evt with
  | Connected ->
    (* A scope left with open content held a response that was cut. *)
    let cut_content_ends =
      if State.is_reading before ~scope then [] else Content.open_ends before
    in
    State.says t (cut_content_ends @ [ Events.Agent_core_stream_connected ])
  | MessageStart { id; model; usage } -> message_start reader t { id; model; usage }
  | MessageDelta { stop_reason; usage } -> message_delta reader t ~stop_reason ~usage
  | MessageStop -> message_stop reader t
  | ContentBlockStart { index; content_type; tool_id; tool_name } ->
    block_start reader t ~index ~content_type ~tool_id ~tool_name
  | ContentBlockDelta { index; delta } -> block_delta reader t ~index delta
  | ContentBlockStop { index } -> block_stop reader t ~index
  | ResponsesOutputItems items ->
    (match Phase.unfinished_calls t.response.phase items with
     | None -> State.silent t
     | Some selected -> Failure.cut_calls t ~selected)
  | InlineContentReplay _ | PromptProgress _ -> State.silent t
  | Ping -> State.says t [ Agent_core_stream_ping ]
  | Timeout reason ->
    (* A stream liveness timeout ends this attempt, not the turn. The scope is
       poisoned like every other attempt failure, so an open tool block is
       quarantined under this kind and a later [fail_stream] finds the failure
       already recorded instead of adding a second diagnostic under another
       kind. *)
    provider_failure t ~reason:(redact_text reason) Sse_timeout
  | StreamIncomplete { reason } ->
    let reason = redact_text reason in
    let cut = Failure.cut t ~reason in
    State.says cut.bridge_state
      (cut.chat_events @ [ State.protocol_error ~reason Sse_stream_incomplete ])
  | SSEError { message; error_type; provider_status = _; report = _; raw = _ } ->
    provider_failure t ?event_type:error_type ~reason:(redact_text message) Sse_error
  | NDJSONError { message; error_type; raw } ->
    provider_failure t ?event_type:error_type ~raw ~reason:(redact_text message)
      Ndjson_error
  | SSEParseFailed { raw; reason } ->
    provider_failure t ~raw ~reason:(redact_text reason) Sse_parse_failed
  | NDJSONParseFailed { raw; reason } ->
    provider_failure t ~raw ~reason:(redact_text reason) Ndjson_parse_failed
  | SSEUndeclaredReasoningMember { declared; member; raw } ->
    provider_failure t ~raw Sse_undeclared_reasoning_member
      ~reason:
        (redact_text
           (Agent_core.Types.undeclared_reasoning_member_reason ~declared ~member))
  | SSEUnknownEventType { event_type; raw } ->
    Failure.poison t ~kind:Sse_unknown_event_type
      ~reason:("unknown provider event type: " ^ event_type)
      ~diagnostic:
        (State.protocol_error ~event_type ~raw_bytes:(String.length raw)
           Sse_unknown_event_type)
  | SSEUnsupportedPart { provider_kind; part; raw } ->
    provider_failure t ~event_type:part ~raw Sse_unsupported_part
      ~reason:(unsupported ~redact_text provider_kind "part" part)
  | SSEUnsupportedResponse { provider_kind; response; raw } ->
    provider_failure t ~event_type:response ~raw Sse_unsupported_response
      ~reason:(unsupported ~redact_text provider_kind "response" response)
;;

(* On a keeper chat request, text, thinking and tool-argument deltas and
   snapshots reach this function already redacted, across delta boundaries,
   by [Keeper_stream_text_redaction]; [redact_text] runs on them a second
   time here. It is the only redaction for the provider error messages,
   unsupported-part reasons and media failure reasons this function
   publishes, and for callers that feed provider events directly. *)
let translate ~redact_text ~base_dir ~stream_scope before evt =
  let t = State.enter before ~scope:stream_scope in
  match admit t ~scope:stream_scope (target evt) with
  | Dropped -> State.silent t
  | Refused { kind; reason } -> Failure.poison t ~kind ~reason
  | Read -> read { redact_text; base_dir; scope = stream_scope } ~before t evt
;;

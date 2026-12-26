(* See [keeper_chat_bridge_tools.mli]. *)

module Content = Keeper_chat_bridge_content
module Events = Keeper_chat_events
module State = Keeper_chat_bridge_state

let no_call : State.call = { row = None; tool_call_id = None }

(* ------------------------------------------------------------------ *)
(* Starts *)

let same_start (a : State.tool) (b : State.tool) =
  Option.equal String.equal a.tool_call_id b.tool_call_id && String.equal a.name b.name
;;

let two_calls_at_one_index (existing : State.tool) (incoming : State.tool) =
  let provider_id = Option.value ~default:"<provider-id-absent>" in
  Printf.sprintf
    "tool-use block index already active: existing tool %s/%s, incoming tool %s/%s"
    (provider_id existing.tool_call_id)
    existing.name
    (provider_id incoming.tool_call_id)
    incoming.name
;;

let named_start t ~scope ~index ~tool_call_id ~name =
  let incoming : State.tool =
    { occurrence = State.occurrence_at t ~scope index
    ; tool_call_id = Some tool_call_id
    ; name
    ; has_arguments = false
    }
  in
  let break call reason =
    State.break_call t ~index call ~reason Tool_start_duplicate_index
  in
  match State.place_at t ~scope index with
  | Free ->
    State.says
      (State.set_block t index (Tool incoming))
      [ Tool_call_start
          { occurrence = incoming.occurrence
          ; tool_call_id = incoming.tool_call_id
          ; tool_call_name = name
          }
      ]
  | Held (Tool existing) when same_start existing incoming && not existing.has_arguments ->
    State.silent t
  | Held (Tool existing) ->
    break (State.call_of_tool existing) (two_calls_at_one_index existing incoming)
  | After_tool stopped ->
    break (State.call_of_tool stopped) "tool-use block start arrived after block stop"
  | Held (Broken_tool call) ->
    State.says t
      [ State.call_error t call ~index ~reason:"tool-use block index already invalid"
          Tool_start_duplicate_index
      ]
  | Held (Native_tool _ | Ended_native_tool _ | Non_tool (Content _)) ->
    break
      { row = None; tool_call_id = incoming.tool_call_id }
      "tool-use block start arrived for an occupied index"
  | Held (Non_tool (Media _)) ->
    break no_call "tool-use block start arrived for an active media block index"
  | Held (Non_tool Broken_media) ->
    State.says t
      [ State.protocol_error ~index
          ~reason:"tool-use block start arrived for an invalid media block index"
          Tool_start_duplicate_index
      ]
;;

let given = function
  | Some word when not (String.equal (String.trim word) "") -> Some word
  | Some _ | None -> None
;;

let start t ~scope ~index ~tool_id ~tool_name =
  match given tool_id, given tool_name with
  | Some tool_call_id, Some name -> named_start t ~scope ~index ~tool_call_id ~name
  | None, _ | _, None ->
    State.break_call t ~index
      (Option.value (State.call_at t ~scope index) ~default:no_call)
      ~reason:"tool-use block start missed tool id or name"
      Tool_start_missing_identity
;;

let unexpected_identity t ~scope ~index ~tool_id =
  let incoming : State.call =
    { row = None; tool_call_id = String_util.option_trim tool_id }
  in
  State.break_call t ~index
    (Option.value (State.call_at t ~scope index) ~default:incoming)
    ~reason:"non-tool content block carried tool id or name"
    Tool_start_missing_identity
;;

let is_media content_type =
  String.equal content_type "image"
  || String.equal content_type "audio"
  || String.equal content_type "document"
;;

let other_header t ~scope ~index ~content_type ~tool_id ~tool_name =
  let native = String.equal content_type Runtime_native_tools.stream_content_type in
  let same_native (existing : Events.native_tool) =
    native
    && Option.equal String.equal tool_id existing.tool_call_id
    && Option.equal String.equal tool_name existing.tool_call_name
  in
  let break call reason =
    State.break_call t ~index call ~reason Tool_start_duplicate_index
  in
  let declared () =
    State.silent
      (State.set_block t index
         (Non_tool (Content (Content.declared_channel content_type))))
  in
  match State.place_at t ~scope index with
  | Free when native ->
    let tool : Events.native_tool =
      { occurrence = State.occurrence_at t ~scope index
      ; tool_call_id = tool_id
      ; tool_call_name = tool_name
      }
    in
    State.says (State.set_block t index (Native_tool tool)) [ Native_tool_start tool ]
  | Free when is_media content_type -> State.silent t
  | Free | Held (Non_tool (Content None)) -> declared ()
  | Held (Non_tool (Content (Some _) | Media _ | Broken_media)) -> State.silent t
  | Held (Native_tool existing) when same_native existing -> State.silent t
  | Held (Native_tool existing | Ended_native_tool existing) ->
    break (State.call_of_native existing)
      "content block header reused a native tool observation index"
  | Held (Tool existing) ->
    break (State.call_of_tool existing)
      "non-tool content block header replaced an active tool occurrence"
  | Held (Broken_tool call) ->
    break call "non-tool content block header reused an invalid index"
  | After_tool stopped ->
    break (State.call_of_tool stopped)
      "non-tool content block header reused a closed tool occurrence"
;;

let non_tool_start t ~scope ~index ~content_type ~tool_id ~tool_name =
  let names_a_tool = Option.is_some tool_id || Option.is_some tool_name in
  if
    names_a_tool
    && not (String.equal content_type Runtime_native_tools.stream_content_type)
  then unexpected_identity t ~scope ~index ~tool_id
  else other_header t ~scope ~index ~content_type ~tool_id ~tool_name
;;

(* ------------------------------------------------------------------ *)
(* Arguments *)

type arguments =
  | Fragment of string
  | Whole of string

let arguments_event ~redact_text ({ occurrence; tool_call_id; _ } : State.tool) = function
  | Fragment args ->
    Events.Tool_call_args { occurrence; tool_call_id; delta = redact_text args }
  | Whole args ->
    Events.Tool_call_args_snapshot
      { occurrence
      ; tool_call_id
      ; snapshot = Command_secret_mask.redact_printed_arguments ~redact_text args
      }
;;

let arguments t ~redact_text ~scope ~index arguments =
  let misplaced t reason =
    State.says t [ State.protocol_error ~index ~reason Tool_args_without_start ]
  in
  match State.place_at t ~scope index with
  | Held (Tool tool) ->
    let t =
      if tool.has_arguments
      then t
      else State.set_block t index (Tool { tool with has_arguments = true })
    in
    State.says t [ arguments_event ~redact_text tool arguments ]
  | Held (Broken_tool call) ->
    State.says t
      [ State.call_error t call ~index
          ~reason:"tool argument event arrived after invalid tool block start"
          Tool_args_without_start
      ]
  | After_tool stopped ->
    State.break_call t ~index
      (State.call_of_tool stopped)
      ~reason:"tool argument event arrived after tool block stop"
      Tool_args_without_start
  | Held (Native_tool _ | Ended_native_tool _ | Non_tool (Content _)) ->
    misplaced t "tool argument event arrived for an occupied non-tool block"
  | Held (Non_tool Broken_media) ->
    misplaced t "tool argument event arrived after invalid media block"
  | Held (Non_tool (Media _)) ->
    misplaced t "tool argument event arrived for a media block"
  | Free ->
    misplaced
      (State.set_block t index (Non_tool (Content None)))
      "tool argument event arrived before tool start"
;;

(* ------------------------------------------------------------------ *)
(* Native tools *)

type native =
  | Absent
  | Running of Events.native_tool
  | Ended

(* The native tool that a report can own: the exact block, in the response
   being read, under the same provider id. *)
let native_at (t : State.t) ~scope ~index ~tool_call_id =
  let same_id (tool : Events.native_tool) =
    Option.equal String.equal tool.tool_call_id tool_call_id
  in
  if not (State.is_reading t ~scope)
  then Absent
  else (
    match State.block_at t index with
    | Some (Native_tool tool) when same_id tool -> Running tool
    | Some (Ended_native_tool tool) when same_id tool -> Ended
    | Some
        (Native_tool _ | Ended_native_tool _ | Tool _ | Broken_tool _ | Non_tool _)
    | None -> Absent)
;;

let unmatched t ~index ~tool_call_id ~reason =
  State.says t
    [ State.protocol_error ~index ?tool_call_id ~reason Tool_occurrence_mapping_invalid ]
;;

let progress (t : State.t) ~redact_text ~scope ~index ~tool_call_id progress =
  let unmatched () =
    unmatched t ~index ~tool_call_id
      ~reason:"native progress has no matching active provider occurrence"
  in
  match t.response.disposition, native_at t ~scope ~index ~tool_call_id with
  | Live, Running tool when Keeper_stream_phase.admits_trailing_events t.response.phase ->
    State.says t
      [ Native_tool_progress
          (tool, Runtime_native_tools.redact_progress redact_text progress)
      ]
  | (Live | Cut | Poisoned), (Running _ | Ended | Absent) -> unmatched ()
;;

let finish (t : State.t) ~redact_text ~scope ~index ~tool_call_id completion =
  match t.response.disposition, native_at t ~scope ~index ~tool_call_id with
  | Poisoned, (Running _ | Ended | Absent) when State.is_reading t ~scope ->
    State.silent t
  | (Live | Cut), Running tool ->
    State.says
      (State.set_block t index (Ended_native_tool tool))
      [ Native_tool_end
          (tool, Runtime_native_tools.redact_completion redact_text completion)
      ]
  | (Live | Cut), Ended -> State.silent t
  | (Live | Cut), Absent | Poisoned, (Running _ | Ended | Absent) ->
    unmatched t ~index ~tool_call_id
      ~reason:"native completion has no matching active provider occurrence"
;;

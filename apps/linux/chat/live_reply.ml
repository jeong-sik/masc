module W = Keeper_chat_wire_t

type run_end =
  | Finished
  | Cancelled
  | Failed of string

type tool_state =
  | Running
  | Awaiting_result
  | Unfinished

type occurrence = {
  scope : int;
  block : int;
}

type tool = {
  occurrence : occurrence;
  name : string;
  arguments : string;
  state : tool_state;
}

(* cut_reply.ml [ownership]: the response whose bytes are kept, the last
   response of a retired attempt, and an unobserved scope seen since. *)
type ownership = {
  admitted : W.response_identity option;
  closed : W.response_identity option;
  unobserved_scope : int option;
}

type t = {
  text : string;
  thinking : string;
  tools : tool list;
  run_end : run_end option;
  unreadable : string list;
  ownership : ownership;
}

let no_owner = { admitted = None; closed = None; unobserved_scope = None }

let empty =
  { text = ""; thinking = ""; tools = []; run_end = None; unreadable = []; ownership = no_owner }

let text t = t.text
let thinking t = t.thinking
let tools t = t.tools
let run_end t = t.run_end
let unreadable t = t.unreadable

(* Whose bytes a text or thinking delta is. *)
type owner =
  | Observed of W.response_identity
  | Unobserved_scope of int option  (** A delta that names only its provider scope, or nothing. *)

(* wire_chat_journal.ml [compare_response_owner]: generation, then scope. *)
let order (a : W.response_identity) (b : W.response_identity) =
  match Int.compare a.content_generation b.content_generation with
  | 0 -> Int.compare a.stream_scope b.stream_scope
  | order -> order

(* cut_reply.ml [admit]: whether to keep the delta's bytes. *)
let admit ownership = function
  | Unobserved_scope None -> (ownership, true)
  | Unobserved_scope (Some _ as scope) -> ({ ownership with unobserved_scope = scope }, true)
  | Observed response ->
    let closed_out =
      match ownership.closed with
      | Some closed -> order response closed <= 0
      | None -> false
    in
    let precedes_current =
      match ownership.admitted with
      | None -> false
      | Some current -> (
        order response current < 0
        || response.content_generation = current.content_generation
           &&
           match ownership.unobserved_scope with
           | Some scope -> response.stream_scope < scope
           | None -> false)
    in
    if closed_out || precedes_current then (ownership, false)
    else ({ ownership with admitted = Some response; unobserved_scope = None }, true)

(* cut_reply.ml [retire_attempt]: the admitted response closes. *)
let retire_attempt ownership =
  let closed =
    match (ownership.admitted, ownership.closed) with
    | Some admitted, None -> Some admitted
    | Some admitted, Some closed -> if order closed admitted < 0 then Some admitted else Some closed
    | None, closed -> closed
  in
  { admitted = None; closed; unobserved_scope = None }

let retired tool =
  match tool.state with
  | Running | Awaiting_result -> { tool with state = Unfinished }
  | Unfinished -> tool

(* A later provider scope starts after the earlier tool batch returned. *)
let retired_if_before ~scope tool = if tool.occurrence.scope < scope then retired tool else tool

let same_occurrence a b = a.scope = b.scope && a.block = b.block

let update occurrence change t =
  {
    t with
    tools =
      List.map
        (fun tool -> if same_occurrence tool.occurrence occurrence then change tool else tool)
        t.tools;
  }

let retire_pending_tools t = { t with tools = List.map retired t.tools }
let close run_end t = { (retire_pending_tools t) with run_end = Some run_end }

let occurrence_of (masc : W.masc_tool_occurrence) =
  { scope = masc.tool_stream_scope; block = masc.tool_call_block_index }

let args_replaced (value : Yojson.Safe.t) =
  match Keeper_chat_wire_j.tool_call_args_replaced_of_string (Yojson.Safe.to_string value) with
  | replaced -> Ok replaced
  | exception Atdgen_runtime.Oj_run.Error message -> Error message
  | exception Yojson.Json_error message -> Error message

let apply_custom t (custom : W.custom) =
  match custom.name with
  | Keeper_turn_started ->
    (* A new turn of the run: what the last one streamed goes. *)
    retire_pending_tools { t with text = ""; thinking = ""; ownership = no_owner }
  | Keeper_runtime_attempt_started ->
    (* A new attempt: the failed one's bytes go, and its responses stay
       closed so a late byte of theirs is dropped. *)
    retire_pending_tools
      { t with text = ""; thinking = ""; ownership = retire_attempt t.ownership }
  | Keeper_tool_call_args_replaced -> (
    match args_replaced custom.value with
    | Ok replaced ->
      let occurrence =
        { scope = replaced.tool_stream_scope; block = replaced.tool_call_block_index }
      in
      update occurrence (fun tool -> { tool with arguments = replaced.snapshot }) t
    | Error message ->
      (* The TUI drops such a frame with a decode warning; the screen shows these. *)
      { t with unreadable = t.unreadable @ [ message ] })
  | Keeper_turn_finished | Keeper_turn_failed | Keeper_connected | Keeper_stream_message_delta
  | Keeper_stream_ping | Keeper_content_block_start | Keeper_content_block_stop
  | Keeper_thinking_signature_delta | Keeper_tool_transcript_committed ->
    (* The TUI draws nothing for these (wire_fleet.ml:3660, 3997-4004): a
       turn's end is not the run's, and the rest repeat what other frames
       carry. *)
    t
  | Keeper_input_part_skipped | Keeper_restore_failed | Masc_event ->
    (* Names of the RunAgentInput route and the events stream, not of
       chat/stream (keeper_chat_wire.atd). *)
    t
  | Keeper_stream_message_start | Keeper_stream_message_stop | Keeper_model_content_activity
  | Keeper_thinking_snapshot | Keeper_reply_details | Keeper_provider_retry
  | Keeper_continuation_checkpoint | Keeper_stream_protocol_error | Keeper_chat_batch_bound
  | Keeper_external_effect_completed | Keeper_tool_call_admitted | Keeper_tool_approval_requested
  | Keeper_tool_approval_settled | Keeper_tool_result_ready | Keeper_native_tool_start
  | Keeper_native_tool_end | Keeper_native_tool_progress | Keeper_media_delta | Keeper_attachment ->
    (* The TUI draws these from their values, which get types in stage 2
       (RFC D1). Until then they change nothing here. *)
    t

let apply_frame t (frame : W.frame) =
  match frame with
  | Text_message_content content ->
    let masc = content.metadata.masc in
    let owner =
      match masc.text_response with
      | Some response -> Observed response
      | None -> Unobserved_scope masc.text_stream_scope
    in
    let ownership, keep = admit t.ownership owner in
    { t with ownership; text = (if keep then t.text ^ content.delta else t.text) }
  | Reasoning_message_content content ->
    let ownership, keep = admit t.ownership (Observed content.metadata.masc.reasoning_response) in
    { t with ownership; thinking = (if keep then t.thinking ^ content.delta else t.thinking) }
  | Tool_call_start start ->
    let occurrence = occurrence_of start.metadata.masc in
    let others =
      List.filter_map
        (fun tool ->
          if same_occurrence tool.occurrence occurrence then None
          else Some (retired_if_before ~scope:occurrence.scope tool))
        t.tools
    in
    {
      t with
      tools =
        others @ [ { occurrence; name = start.tool_call_name; arguments = ""; state = Running } ];
    }
  | Tool_call_args args ->
    update (occurrence_of args.metadata.masc)
      (fun tool -> { tool with arguments = tool.arguments ^ args.delta })
      t
  | Tool_call_end tool_end ->
    update (occurrence_of tool_end.metadata.masc)
      (fun tool ->
        match tool.state with
        | Running -> { tool with state = Awaiting_result }
        | Awaiting_result | Unfinished -> tool)
      t
  | Custom custom -> apply_custom t custom
  | Run_finished finished -> (
    match finished.outcome.kind with
    | Run_succeeded -> close Finished t
    | Run_cancelled -> close Cancelled t)
  | Run_error error -> close (Failed error.message) t
  | Run_started _ | Text_message_start _ | Text_message_end _ | Reasoning_start _
  | Reasoning_message_start _ | Reasoning_message_end _ | Reasoning_end _ | Messages_snapshot _ ->
    (* RUN_STARTED is the acceptance, which the operation keeps. The message
       and reasoning boundaries add nothing the deltas do not
       (wire_fleet.ml:4048-4054). This stream never sends MESSAGES_SNAPSHOT. *)
    t

let apply t frame =
  match t.run_end with
  | Some (Finished | Cancelled | Failed _) -> t
  | None -> apply_frame t frame

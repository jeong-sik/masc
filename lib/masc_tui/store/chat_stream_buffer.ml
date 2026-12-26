open Masc_tui_protocol

type t = Fleet_state.chat_stream_buffer
type tool = Fleet_state.active_tool_call

let fresh ~from_observer ~operation_id ~request_id : t =
  {
    request_id;
    operation_id;
    execution_id = None;
    batch_bindings = [];
    turn_ref = None;
    run_started = false;
    interrupting = false;
    text = "";
    text_ownership = Cut_reply.fresh_ownership;
    thinking = "";
    model_activity = Model_activity.idle;
    tools = [];
    attachments = [];
    active_runtime_id = None;
    attempt_index = None;
    retry_notice = None;
    checkpoint_notice = None;
    protocol_warning = None;
    active = true;
    ended = false;
    terminal_seen = false;
    tool_only_settled = false;
    last_error = None;
    from_observer;
    seen_positions = Fleet_state.Position_set.empty;
  }

let or_held incoming held =
  match incoming with Some _ -> incoming | None -> held

let running (b : t) = { b with run_started = true; active = true }

(* --- Reading --- *)

let current_model_content (b : t) = Model_activity.current_channel b.model_activity

let current_tool (b : t) =
  let receiving_content = Option.is_some (current_model_content b) in
  List.fold_left
    (fun newest (tool : tool) ->
      match tool.tool_state with
      | Tool_result_pending { model_output_after_close = true } when receiving_content ->
          newest
      | Tool_pending | Tool_result_pending _ -> Some tool
      | Tool_settled | Tool_unfinished -> newest)
    None b.tools

let belongs_to ~operation_id (b : t) =
  String.equal b.request_id operation_id
  || Option.equal String.equal b.operation_id (Some operation_id)

let is_bound ~member_id ~execution_id (b : t) =
  List.exists
    (fun (member, execution) ->
      String.equal member member_id && String.equal execution execution_id)
    b.batch_bindings

let is_batch_sibling ~operation_id (b : t) =
  match b.execution_id with
  | None -> false
  | Some execution_id ->
      String.equal execution_id operation_id
      || is_bound ~member_id:operation_id ~execution_id b

(* --- Frame positions --- *)

let max_seen_positions = 4096

let saw position (b : t) =
  match position with
  | Some position -> Fleet_state.Position_set.mem position b.seen_positions
  | None -> false

let see position (b : t) =
  match position with
  | Some position when not (Fleet_state.Position_set.mem position b.seen_positions) ->
      let seen = Fleet_state.Position_set.add position b.seen_positions in
      let seen_positions =
        if Fleet_state.Position_set.cardinal seen > max_seen_positions then
          Fleet_state.Position_set.remove (Fleet_state.Position_set.min_elt seen) seen
        else seen
      in
      { b with seen_positions }
  | Some _ | None -> b

(* --- The run --- *)

let name_operation operation_id (b : t) =
  { b with operation_id = or_held operation_id b.operation_id }

(* This is the operation's state when the submit was taken. The replay of a
   settled operation still follows, and then the end of its run, which ends the
   stream (RFC-agui-1-0-conformance D2 「응답 머리」). So no state ends it here. *)
let accept (state : Keeper_chat_operation.State_name.t) (b : t) =
  match state with
  | Running -> running b
  | Queued -> { b with active = b.run_started }
  | Succeeded | Failed | Cancelled -> { b with active = false }

let restart ~text_ownership ~model_activity (b : t) =
  {
    (running b) with
    turn_ref = None;
    text = "";
    text_ownership;
    thinking = "";
    model_activity;
    tools = Fleet_turns.retire_pending_tools b.tools;
    retry_notice = None;
  }

let start_run b =
  {
    (restart ~text_ownership:Cut_reply.fresh_ownership
       ~model_activity:Model_activity.idle b)
    with
    checkpoint_notice = None;
    protocol_warning = None;
  }

let start_attempt ~runtime_id ~attempt_index (b : t) =
  {
    (restart
       ~text_ownership:(Cut_reply.retire_attempt b.text_ownership)
       ~model_activity:(Model_activity.retire b.model_activity)
       b)
    with
    active_runtime_id = or_held runtime_id b.active_runtime_id;
    attempt_index = or_held attempt_index b.attempt_index;
  }

let settle (b : t) =
  {
    b with
    active = false;
    ended = true;
    terminal_seen = true;
    interrupting = false;
    tools = Fleet_turns.retire_pending_tools b.tools;
  }

let unless_blank text ~held =
  if String.equal (String.trim text) "" then held else text

let end_turn ~turn_ref ~reply (b : t) =
  {
    (settle b) with
    turn_ref = or_held turn_ref b.turn_ref;
    text = Option.fold reply ~none:b.text ~some:(unless_blank ~held:b.text);
  }

let fail message b = { (settle b) with last_error = Some message }

let suspend (b : t) =
  {
    b with
    active = false;
    ended = true;
    interrupting = false;
    tools = Fleet_turns.suspend_pending_tools b.tools;
  }

let resume ~operation_id (b : t) =
  {
    b with
    operation_id = Some operation_id;
    from_observer = true;
    active = true;
    ended = false;
    last_error = None;
    tools = Fleet_turns.reopen_suspended_tools b.tools;
  }

(* --- What the model sends ---

   A provider can write text after a tool block closes and before the tool
   runs. While that text is open it is what the stream is doing. A later scope
   starts only after the tools of the one before have returned. *)

let is_from_earlier_scope ~stream_scope (tool : tool) =
  Option.exists (fun scope -> scope < stream_scope) tool.stream_scope

let retire_from_earlier_scope ~stream_scope tool =
  if is_from_earlier_scope ~stream_scope tool then Fleet_turns.retire_pending_tool tool
  else tool

let start_response ~content_generation ~stream_scope (b : t) =
  let owner = { Wire_chat_journal.content_generation; stream_scope } in
  let current = Model_activity.response_owner b.model_activity in
  let order = Option.map (Wire_chat_journal.compare_response_owner owner) current in
  if Option.exists (fun order -> order < 0) order then b
  else
    match Cut_reply.admit b.text_ownership (Observed_response owner) with
    | Drop -> b
    | Append text_ownership when Option.equal Int.equal order (Some 0) ->
        { b with text_ownership }
    | Append text_ownership ->
        let tools =
          match current with
          | Some prior when prior.content_generation < content_generation ->
              Fleet_turns.retire_pending_tools b.tools
          | Some _ | None -> List.map (retire_from_earlier_scope ~stream_scope) b.tools
        in
        { b with model_activity = Model_activity.start_response owner; text_ownership; tools }

let stop_response owner (b : t) =
  let model_activity = Model_activity.stop_response b.model_activity owner in
  if model_activity == b.model_activity then b else { b with model_activity }

let note_output_after ~stream_scope (tool : tool) =
  if is_from_earlier_scope ~stream_scope tool then Fleet_turns.retire_pending_tool tool
  else
    match tool.tool_state with
    | Tool_result_pending { model_output_after_close = false } ->
        { tool with tool_state = Tool_result_pending { model_output_after_close = true } }
    | Tool_pending | Tool_result_pending _ | Tool_settled | Tool_unfinished -> tool

(* The same list when nothing changes: this runs for every delta. *)
let rec tools_during_output ~stream_scope tools =
  match tools with
  | [] -> tools
  | tool :: rest ->
      let next = note_output_after ~stream_scope tool in
      let next_rest = tools_during_output ~stream_scope rest in
      if next == tool && next_rest == rest then tools else next :: next_rest

let note_content (activity : Wire_chat_stream.model_content_activity) (b : t) =
  match Model_activity.note_content b.model_activity activity with
  | None -> b
  | Some model_activity ->
      let tools =
        match activity.content_state with
        | Content_observed ->
            tools_during_output ~stream_scope:activity.owner.stream_scope b.tools
        | Content_ended -> b.tools
      in
      if model_activity == b.model_activity && tools == b.tools then b
      else { b with model_activity; tools }

let admit (owner : Wire_chat_journal.text_owner) (b : t) =
  match owner, Model_activity.response_owner b.model_activity with
  | Observed_response incoming, Some current
    when Wire_chat_journal.compare_response_owner incoming current < 0 ->
      Cut_reply.Drop
  | (Observed_response _ | Server_text), (Some _ | None) ->
      Cut_reply.admit b.text_ownership owner

(* The bytes are the evidence that output followed a closed tool. The bridge
   writes one activity line for a content block, so a block that was already
   open when the tool closed has no second line to say it kept going. *)
let tools_during_bytes ~bytes (owner : Wire_chat_journal.text_owner) tools =
  match owner with
  | Observed_response { stream_scope; _ } when not (String.equal bytes "") ->
      tools_during_output ~stream_scope tools
  | Observed_response _ | Server_text -> tools

let take_output ~owner ~channel bytes (write : t -> t) (b : t) =
  match admit owner b with
  | Cut_reply.Drop -> None
  | Append text_ownership ->
      Some
        {
          (write (running b)) with
          text_ownership;
          model_activity = Model_activity.note_delta b.model_activity channel bytes;
          tools = tools_during_bytes ~bytes owner b.tools;
          retry_notice = None;
        }

let append_text ~owner delta =
  take_output delta ~owner ~channel:Content_text (fun (b : t) ->
      { b with text = b.text ^ delta })

let append_thinking ~owner delta =
  take_output delta ~owner:(Observed_response owner) ~channel:Content_thinking
    (fun (b : t) -> { b with thinking = b.thinking ^ delta })

let replace_thinking ~owner snapshot =
  take_output snapshot ~owner:(Observed_response owner) ~channel:Content_thinking
    (fun (b : t) -> { b with thinking = snapshot })

(* The outcomes [Keeper_turn_outcome] gives a turn that leaves no reply row. *)
let leaves_no_reply = function
  | Some ("external_effect_completed" | "no_visible_reply") -> true
  | Some _ | None -> false

let take_reply ~reply ~turn_ref ~turn_outcome (b : t) =
  let no_reply = leaves_no_reply turn_outcome in
  {
    (running b) with
    turn_ref = or_held turn_ref b.turn_ref;
    text = (if no_reply then b.text else unless_blank reply ~held:b.text);
    tool_only_settled = b.tool_only_settled || no_reply;
    model_activity = Model_activity.retire b.model_activity;
  }

let attach image (b : t) =
  let file = Wire_chat_history.retained_file image in
  let holds held = String.equal (Wire_chat_history.retained_file held) file in
  if List.exists holds b.attachments then b
  else { b with attachments = b.attachments @ [ image ] }

(* --- Tools --- *)

let new_tool ~tool_use_id ~tool_name : tool =
  {
    tool_use_id;
    provider_tool_call_id = None;
    stream_scope = None;
    tool_name;
    execution_id = None;
    args_preview = None;
    progress_label = None;
    tool_state = Tool_pending;
    suspended_state = None;
    ok = None;
    output_preview = None;
  }

let has_id tool_use_id (tool : tool) = String.equal tool.tool_use_id tool_use_id

let change_tool ~tool_use_id change (b : t) =
  {
    b with
    tools =
      List.map (fun tool -> if has_id tool_use_id tool then change tool else tool) b.tools;
  }

let is_open (tool : tool) =
  match tool.tool_state with
  | Tool_pending | Tool_result_pending _ -> true
  | Tool_settled | Tool_unfinished -> false

let start_tool ~tool_use_id ~provider_tool_call_id ~stream_scope ~tool_name
    ~args_preview (b : t) =
  let replaced =
    match stream_scope, Model_activity.response_owner b.model_activity with
    | Some scope, Some current -> scope < current.stream_scope
    | Some _, None | None, (Some _ | None) -> false
  in
  if replaced then None
  else
    let others = List.filter (fun tool -> not (has_id tool_use_id tool)) b.tools in
    let others =
      match stream_scope with
      | Some stream_scope -> List.map (retire_from_earlier_scope ~stream_scope) others
      | None -> others
    in
    let tool =
      { (new_tool ~tool_use_id ~tool_name) with
        provider_tool_call_id; stream_scope; args_preview }
    in
    Some
      {
        (running b) with
        model_activity = Model_activity.end_unowned b.model_activity;
        tools = others @ [ tool ];
        retry_notice = None;
      }

let take_arguments ~tool_use_id (arguments : Wire_chat_stream.tool_arguments) b =
  running b
  |> change_tool ~tool_use_id (fun (tool : tool) ->
         let args =
           match arguments with
           | Args_replaced text -> text
           | Args_appended delta -> Option.value tool.args_preview ~default:"" ^ delta
         in
         { tool with args_preview = Some args })

let close_tool ~tool_use_id =
  change_tool ~tool_use_id (fun (tool : tool) ->
      match tool.tool_state with
      | Tool_pending ->
          { tool with tool_state = Tool_result_pending { model_output_after_close = false } }
      | Tool_result_pending _ | Tool_settled | Tool_unfinished -> tool)

let unnamed_tool = "tool"

let finish_tool ~tool_use_id ~tool_name ~execution_id ~ok ~output_preview (b : t) =
  let b =
    if List.exists (has_id tool_use_id) b.tools then b
    else { b with tools = b.tools @ [ new_tool ~tool_use_id ~tool_name:unnamed_tool ] }
  in
  running b
  |> change_tool ~tool_use_id (fun (tool : tool) ->
         {
           tool with
           tool_name = Option.value tool_name ~default:tool.tool_name;
           execution_id = or_held execution_id tool.execution_id;
           tool_state = Tool_settled;
           ok = or_held ok tool.ok;
           output_preview = or_held output_preview tool.output_preview;
         })

let with_label ~tool_name ~label (tool : tool) =
  if is_open tool then
    {
      tool with
      progress_label = Some label;
      tool_name = Option.value tool_name ~default:tool.tool_name;
    }
  else tool

let label_tool ~tool_use_id ~tool_name ~label =
  change_tool ~tool_use_id (with_label ~tool_name ~label)

let rec change_first matches change = function
  | [] -> []
  | tool :: rest when matches tool -> change tool :: rest
  | tool :: rest -> tool :: change_first matches change rest

let label_approval ~tool_use_id ~tool_name ~label (b : t) =
  let is_named (tool : tool) =
    has_id tool_use_id tool
    || Option.equal String.equal tool.provider_tool_call_id (Some tool_use_id)
  in
  let is_likely (tool : tool) =
    is_open tool
    &&
    match tool_name with
    | Some name -> String.equal tool.tool_name name
    | None ->
        Option.equal String.equal tool.progress_label
          (Some Wire_chat_stream.awaiting_approval_label)
  in
  let with_label = with_label ~tool_name ~label in
  let tools =
    if List.exists is_named b.tools then
      List.map (fun tool -> if is_named tool then with_label tool else tool) b.tools
    else change_first is_likely with_label b.tools
  in
  { b with tools }

(* --- Notices --- *)

let note_retry ~runtime_id ~attempt ~max_retries ~retry_delay_ms ~error_status (b : t) =
  let runtime = Option.fold ~none:"" ~some:(fun id -> id ^ " · ") runtime_id in
  let status = Option.fold ~none:"" ~some:(Printf.sprintf "HTTP %d · ") error_status in
  {
    b with
    active_runtime_id = or_held runtime_id b.active_runtime_id;
    retry_notice =
      Some
        (Printf.sprintf "%s%sretry %d/%d (%dms)" runtime status attempt max_retries
           retry_delay_ms);
  }

let note_checkpoint message (b : t) = { b with checkpoint_notice = Some message }

let warn ~kind ~reason (b : t) =
  let warning = Option.fold reason ~none:kind ~some:(fun reason -> kind ^ ": " ^ reason) in
  { b with protocol_warning = Some warning }

let quarantine_tool ~tool_use_id ~kind ~reason b =
  change_tool ~tool_use_id Fleet_turns.retire_pending_tool b |> warn ~kind ~reason

let note_external_effect (b : t) = { b with tool_only_settled = true }

let note_batch_member ~member_id ~execution_id (b : t) =
  if is_bound ~member_id ~execution_id b then b
  else { b with batch_bindings = (member_id, execution_id) :: b.batch_bindings }

let bind ~member_id ~execution_id b =
  { (note_batch_member ~member_id ~execution_id b) with execution_id = Some execution_id }

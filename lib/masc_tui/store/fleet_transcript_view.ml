open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let cycle_origin_mode t =
  let chat_origin_mode =
    match t.Fleet_state.chat_origin_mode with
    | Fleet_state.Display_origin_bare -> Fleet_state.Display_origin_inline
    | Fleet_state.Display_origin_inline -> Fleet_state.Display_origin_row
    | Fleet_state.Display_origin_row -> Fleet_state.Display_origin_bare
  in
  { t with Fleet_state.chat_origin_mode }

let set_tools_mode chat_tools_mode t =
  { t with chat_tools_mode; Fleet_state.chat_turn_details_expanded = false }

let cycle_tools_mode t =
  let chat_tools_mode =
    match t.Fleet_state.chat_tools_mode with
    | Slash.Tools_compact -> Slash.Tools_results
    | Slash.Tools_results -> Slash.Tools_full
    | Slash.Tools_full -> Slash.Tools_compact
  in
  let chat_turn_details_expanded =
    match chat_tools_mode with
    | Slash.Tools_compact -> false
    | Slash.Tools_results | Slash.Tools_full -> t.Fleet_state.chat_turn_details_expanded
  in
  { t with Fleet_state.chat_tools_mode; chat_turn_details_expanded }

let cycle_thinking_mode t =
  let chat_thinking_mode =
    match t.Fleet_state.chat_thinking_mode with
    | Fleet_state.Thinking_folded -> Fleet_state.Thinking_full
    | Fleet_state.Thinking_full -> Fleet_state.Thinking_hidden
    | Fleet_state.Thinking_hidden -> Fleet_state.Thinking_folded
  in
  { t with Fleet_state.chat_thinking_mode }

let toggle_turn_details t =
  let expanded =
    t.Fleet_state.chat_turn_details_expanded
    ||
    match t.Fleet_state.chat_tools_mode with
    | Slash.Tools_compact -> false
    | Slash.Tools_results | Slash.Tools_full -> true
  in
  if expanded then
    {
      t with
      Fleet_state.chat_turn_details_expanded = false;
      chat_tools_mode = Slash.Tools_compact;
    }
  else
    {
      t with
      Fleet_state.chat_turn_details_expanded = true;
      chat_tools_mode = Slash.Tools_full;
    }

let move_chat_scroll ?max_scroll ~delta t =
  let next =
    match max_scroll with
    | None -> max 0 (t.Fleet_state.chat_scroll_offset + delta)
    | Some hi ->
        let hi = max 0 hi in
        let base = min hi t.Fleet_state.chat_scroll_offset in
        max 0 (min hi (base + delta))
  in
  { t with Fleet_state.chat_scroll_offset = next }

let reset_chat_scroll t = { t with Fleet_state.chat_scroll_offset = 0 }

let turn_records_for ~keeper t =
  match Fleet_state.String_map.find_opt keeper t.Fleet_state.turn_records with
  | Some obs -> obs
  | None -> Observed.unreported

let set_turn_records ~keeper obs t =
  { t with Fleet_state.turn_records = Fleet_state.String_map.add keeper obs t.Fleet_state.turn_records }

let cut_reply_for ~keeper ~operation_id t =
  match Fleet_state.Operation_map.find_opt (keeper, operation_id) t.Fleet_state.cut_replies with
  | Some obs -> obs
  | None -> Observed.unreported

let set_cut_reply ~keeper ~operation_id obs t =
  {
    t with
    Fleet_state.cut_replies = Fleet_state.Operation_map.add (keeper, operation_id) obs t.Fleet_state.cut_replies;
  }

(* A failure row stands for a cut reply when it is the first failure row of
   its operation and no assistant row of that operation is in the history.
   An assistant row with a delivery key sits only in the operation's
   Terminal_result slot (Keeper_chat_store_delivery_rules.validate_delivery_role),
   so it is the operation's delivered reply; a settled failure appended after
   it is a separate fact, not a cut (Keeper_chat_store
   .append_settled_failure_once). One operation can leave two failure rows,
   a Terminal_result one and a Settled_failure one; the reply is drawn once.
   The words said before the operation stopped for an approval have a row of
   their own. [Cut_reply] reads the journal to the end of that run, so when the
   operation fails later its text is those same words. *)
let cut_reply_rows ~keeper t =
  let messages =
    match Fleet_state.String_map.find_opt keeper t.Fleet_state.chat_histories with
    | None -> []
    | Some obs -> (
        match Observed.to_option obs with
        | Some (page : Wire_chat_history.chat_history_page) -> page.messages
        | None -> [])
  in
  let replied =
    List.fold_left
      (fun acc (m : Wire_chat_history.chat_message) ->
        let said =
          match Wire_chat_history.terminal_operation m with
          | Some _ as answered -> answered
          | None -> Wire_chat_history.waiting_words_operation m
        in
        match m.role, said with
        | Wire_chat_history.Role_assistant, Some op -> Fleet_state.String_set.add op acc
        | ( ( Wire_chat_history.Role_user
            | Wire_chat_history.Role_peer _
            | Wire_chat_history.Role_assistant
            | Wire_chat_history.Role_system
            | Wire_chat_history.Role_approval _
            | Wire_chat_history.Role_tool
            | Wire_chat_history.Role_request_failure )
          , (Some _ | None) ) ->
            acc)
      Fleet_state.String_set.empty messages
  in
  let _, rows =
    List.fold_left
      (fun (seen, rows) (m : Wire_chat_history.chat_message) ->
        match m.role, Wire_chat_history.terminal_operation m with
        | Wire_chat_history.Role_request_failure, Some op ->
            if Fleet_state.String_set.mem op seen || Fleet_state.String_set.mem op replied then
              (seen, rows)
            else (Fleet_state.String_set.add op seen, (m.id, op) :: rows)
        | ( ( Wire_chat_history.Role_user
            | Wire_chat_history.Role_peer _
            | Wire_chat_history.Role_assistant
            | Wire_chat_history.Role_system
            | Wire_chat_history.Role_approval _
            | Wire_chat_history.Role_tool
            | Wire_chat_history.Role_request_failure )
          , (Some _ | None) ) ->
            (seen, rows))
      (Fleet_state.String_set.empty, []) messages
  in
  List.rev rows

let cut_replies_by_row ~keeper t =
  List.fold_left
    (fun acc (row_id, operation_id) ->
      match
        Option.bind
          (Observed.to_option (cut_reply_for ~keeper ~operation_id t))
          Cut_reply.text
      with
      | Some text -> Fleet_state.String_map.add row_id text acc
      | None -> acc)
    Fleet_state.String_map.empty
    (cut_reply_rows ~keeper t)

(* A history with an answer keeps it, and the read it holds, as before: a
   failure settled into it would turn it stale, and the planner reads only
   freshness until RFC #55665 stage 2, so it would ask again on every plan. *)
let mark_chat_history_failed ~keeper ~failure t =
  match Fleet_state.String_map.find_opt keeper t.Fleet_state.chat_histories with
  | (None | Some (Observed.Loading _ | Observed.Unreported | Observed.Failed _)) as
    held ->
      {
        t with
        Fleet_state.chat_histories =
          Fleet_state.String_map.add keeper
            (Observed.settle
               (Observed.answer_failed failure)
               (Option.value held ~default:Observed.unreported))
            t.Fleet_state.chat_histories;
      }
  | Some (Observed.Value _ | Observed.Absent) -> t

let mark_chat_history_stale ~keeper t =
  match Fleet_state.String_map.find_opt keeper t.Fleet_state.chat_histories with
  | None -> t
  | Some hist ->
      {
        t with
        Fleet_state.chat_histories =
          Fleet_state.String_map.add keeper (Observed.invalidate hist) t.Fleet_state.chat_histories;
      }

let mark_stale_all t =
  {
    t with
    Fleet_state.shell = Observed.invalidate t.Fleet_state.shell;
    keepers = Observed.invalidate t.Fleet_state.keepers;
    turns = Observed.invalidate t.Fleet_state.turns;
    turns_background_refresh = false;
    turn_records = Fleet_state.String_map.map Observed.invalidate t.Fleet_state.turn_records;
    fleet_reading = Observed.invalidate t.Fleet_state.fleet_reading;
    chat_histories = Fleet_state.String_map.map Observed.invalidate t.Fleet_state.chat_histories;
    chat_queues = Fleet_state.String_map.map (fun q -> { q with Fleet_state.read = Observed.invalidate q.Fleet_state.read }) t.Fleet_state.chat_queues;
    cut_replies = Fleet_state.Operation_map.map Observed.invalidate t.Fleet_state.cut_replies;
  }

let document_page_in_map ~url map =
  let key = Wire_attachment.canonical_attachment_base_path url in
  if String.equal key "" then 1
  else
    match Fleet_state.String_map.find_opt key map with
    | Some p when p >= 1 -> p
    | Some _ | None -> 1

let document_page_for ~url t = document_page_in_map ~url t.Fleet_state.document_pages

let set_document_page ~url ~page t =
  let key = Wire_attachment.canonical_attachment_base_path url in
  if String.equal key "" then t
  else
    let clamped = Int.max 1 page in
    let document_pages =
      if clamped <= 1 then Fleet_state.String_map.remove key t.Fleet_state.document_pages
      else Fleet_state.String_map.add key clamped t.Fleet_state.document_pages
    in
    { t with Fleet_state.document_pages }

let equal_document_pages a b = Fleet_state.String_map.equal Int.equal a b

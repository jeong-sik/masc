open Masc_tui_core
open Masc_tui_protocol
module Typography = Masc_tui_ui.Typography
module Page = Queue_drawer_page

let one_line = String.map (function '\n' | '\r' -> ' ' | c -> c)
let is_blank text = String.equal (String.trim text) ""

let is_fresh = function
  | Observed.Value { freshness = Observed.Fresh; _ } -> true
  | Observed.Value { freshness = Observed.Stale; _ }
  | Observed.Failed _ | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
      false

(* ------------------------------------------------------------------ *)
(* Above the queue *)

let work (m : Model.t) ~keeper =
  match Chat_live_phase.keeper_work_overview ~model:m ~keeper with
  | [] -> []
  | overview ->
      let heading = Say.make ~ko:"Keeper 작업" ~en:"Keeper work" in
      let row = function
        | Chat_live_phase.Work_status status -> Page.Activity status
        | Chat_live_phase.Work_detail line -> Page.Text (Body, Say.resolve m.lang line)
      in
      (Page.Text (Heading, Say.resolve m.lang heading) :: List.map row overview)
      @ [ Page.Blank ]

let attention_row (m : Model.t) (entry : Attention.entry) =
  let kind =
    match entry.kind with
    | Health.Held_tool_approval _ -> Say.make ~ko:"[도구]" ~en:"[TOOL]"
    | Health.Pending_ask _ -> Say.make ~ko:"[질문]" ~en:"[ASK]"
    | Health.Goal_confirmation _ -> Say.make ~ko:"[목표]" ~en:"[GOAL]"
  in
  let sending = Attention.is_in_flight ~id:entry.id m.attention in
  let checking = Attention.is_checking ~id:entry.id m.attention in
  let state =
    if sending then Say.make ~ko:" (전송 중)" ~en:" (in flight)"
    else if checking then Say.make ~ko:" (재확인 필요)" ~en:" (refresh required)"
    else Say.literal ""
  in
  let keeper = Option.fold ~none:"" ~some:(fun name -> " @" ^ name) entry.keeper in
  let summary = one_line (String.trim entry.summary) in
  Page.Text
    ( (if sending || checking then Quiet else Status Theme.Status_attention),
      Printf.sprintf "  %s%s %s%s%s" (Say.resolve m.lang kind) keeper entry.title
        (Say.resolve m.lang state)
        (if String.equal summary "" then "" else Typography.sep_dot ^ summary) )

let attention (m : Model.t) =
  match m.attention.items with
  | [] -> []
  | items ->
      let count = List.length items in
      let heading =
        Say.make
          ~ko:(Printf.sprintf "대기 중인 승인·확인 (%d건)" count)
          ~en:(Printf.sprintf "Pending Attention / Approvals (%d)" count)
      in
      (Page.Text (Heading, Say.resolve m.lang heading) :: List.map (attention_row m) items)
      @ [ Page.Blank ]

let running_batch (m : Model.t) (queue : Fleet_state.chat_queue) =
  let row (batch : Wire_chat_operations.running_chat_batch) =
    let name =
      if is_fresh queue.read then Say.make ~ko:"실행 중인 묶음" ~en:"Running batch"
      else Say.make ~ko:"마지막 확인 묶음" ~en:"Last observed batch"
    in
    let size =
      Say.make
        ~ko:(Printf.sprintf "요청 %d개" batch.member_count)
        ~en:(Printf.sprintf "%d requests" batch.member_count)
    in
    Page.Text (Body, Say.resolve m.lang (Say.concat ~sep:Typography.sep_dot [ name; size ]))
  in
  Option.to_list (Option.map row queue.running_batch)

let queue_heading (m : Model.t) (queue : Fleet_state.chat_queue) =
  let say ~ko ~en = Say.resolve m.lang (Say.make ~ko ~en) in
  match queue.read with
  | Observed.Value _ ->
      let name =
        if is_fresh queue.read then say ~ko:"서버 대기열" ~en:"Server queue"
        else say ~ko:"서버 대기열 · 마지막 조회" ~en:"Server queue · last read"
      in
      Page.Text (Heading, Printf.sprintf "%s (%d)" name (List.length queue.operations))
  | Observed.Failed { reason; _ } ->
      let name =
        if List.is_empty queue.operations then
          say ~ko:"서버 대기열 조회 실패" ~en:"Server queue read failed"
        else
          say ~ko:"서버 대기열 조회 실패 · 마지막 관측"
            ~en:"Server queue read failed · last observed rows"
      in
      Page.Text (Status Theme.Status_critical, name ^ Typography.sep_dot ^ reason)
  | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
      Page.Text
        ( Quiet,
          if Option.is_none (Model.target_keeper m) then
            say ~ko:"Keeper를 선택하세요" ~en:"Select a Keeper"
          else say ~ko:"서버 대기열 조회 중…" ~en:"Reading server queue…" )

let above_requests m ~keeper queue =
  List.concat
    [ work m ~keeper; attention m; running_batch m queue; [ queue_heading m queue ] ]

(* ------------------------------------------------------------------ *)
(* The request that [n] runs next *)

type run_next = {
  keeper : string;
  request_id : string;
  body : string;
  interrupt_token : string option;
}

let is_queued = function
  | Keeper_chat_operation.State_name.Queued -> true
  | Keeper_chat_operation.State_name.Running | Keeper_chat_operation.State_name.Succeeded
  | Keeper_chat_operation.State_name.Failed | Keeper_chat_operation.State_name.Cancelled ->
      false

let first_waiting (queue : Fleet_state.chat_queue) =
  match queue.operations with
  | { id; state; message = Some body; _ } :: _
    when is_fresh queue.read && is_queued state && not (is_blank body) ->
      Some (Keeper_chat_operation.Operation_id.to_string id, body)
  | _ :: _ | [] -> None

let sent_from_here (m : Model.t) ~keeper ~request_id ~body =
  let waits_as_sent (tx : Drafts.pending_message) =
    match tx.state with
    | Drafts.Queued ->
        Option.equal String.equal tx.operation_id (Some request_id)
        && String.equal tx.body body
    | Drafts.Sending | Drafts.Pending_processing | Drafts.Confirming_delivery
    | Drafts.Interrupting | Drafts.Delivered | Drafts.No_operation_record
    | Drafts.Failed_retryable _ ->
        false
  in
  List.exists waits_as_sent (Drafts.pending_txs_for_keeper ~keeper m.drafts)

let running_turn (m : Model.t) ~keeper =
  let token (row : Wire_keeper_turns.keeper_turn_row) =
    match row.state with
    | Wire_keeper_turns.Turn_active { interrupt_token; _ }
      when String.equal keeper row.keeper_name
           && not
                (Fleet_turn_interrupts.is_turn_interrupting ~keeper ~interrupt_token
                   m.fleet) ->
        Some interrupt_token
    | Wire_keeper_turns.Turn_active _ | Wire_keeper_turns.Turn_idle
    | Wire_keeper_turns.Turn_unavailable _ ->
        None
  in
  if is_fresh m.fleet.turns then
    Option.bind (Observed.to_option m.fleet.turns) (List.find_map token)
  else None

let run_next (m : Model.t) =
  let is_open =
    Option.equal Nav.equal_overlay m.nav.overlay
      (Some (Nav.Queue_context Nav.Drawer_queue))
    && not (Model.equal_breakpoint m.breakpoint Model.Micro)
  in
  let ( let* ) = Option.bind in
  let* keeper = if is_open then Model.target_keeper m else None in
  let queue = Fleet_chat_stream.chat_queue_for ~keeper m.fleet in
  let* request_id, body = first_waiting queue in
  let is_shown =
    m.nav.queue_scroll_offset = 0
    && Page.total_height (above_requests m ~keeper queue) < (Page.body_on_screen m).h
  in
  if is_shown && sent_from_here m ~keeper ~request_id ~body then
    Some { keeper; request_id; body; interrupt_token = running_turn m ~keeper }
  else None

(* ------------------------------------------------------------------ *)
(* The queue and what this session holds *)

let run_next_label (request : run_next) =
  match request.interrupt_token with
  | Some _ -> Say.make ~ko:"[n] 맨 앞으로 · 현재 턴 중단 요청" ~en:"[n] Prioritize and request interrupt"
  | None -> Say.make ~ko:"[n] 맨 앞으로" ~en:"[n] Prioritize"

let request_row (m : Model.t) ~next index (operation : Wire_chat_operations.chat_operation) =
  let body = one_line (Option.value operation.message ~default:"") in
  let id = Keeper_chat_operation.Operation_id.to_string operation.id in
  match next with
  | Some ({ request_id; _ } as request) when String.equal id request_id ->
      let action = run_next_label request in
      Page.Text
        (Accent, Printf.sprintf "  › %s · %s" (Say.resolve m.lang action) (String.trim body))
  | Some _ | None -> Page.Text (Body, Printf.sprintf "  %d. %s" (index + 1) body)

let transmission_row (m : Model.t) (tx : Drafts.pending_message) =
  let mode =
    match tx.mode with
    | Drafts.Mode_direct -> Say.make ~ko:"[직접]" ~en:"[Direct]"
    | Drafts.Mode_steer -> Say.make ~ko:"[방향 수정]" ~en:"[Steer]"
    | Drafts.Mode_follow_up -> Say.make ~ko:"[후속]" ~en:"[FollowUp]"
  in
  let status, state =
    match tx.state with
    | Drafts.Delivered ->
        (Theme.Status_ok, Say.make ~ko:"전송 완료" ~en:"Delivered")
    | Drafts.No_operation_record -> (Theme.Status_attention, Drafts.absence_notice tx)
    | Drafts.Failed_retryable { reason } ->
        ( Theme.Status_critical,
          Say.make ~ko:("전송 실패: " ^ reason) ~en:("Send failed: " ^ reason) )
    | Drafts.Queued | Drafts.Sending | Drafts.Pending_processing
    | Drafts.Confirming_delivery | Drafts.Interrupting ->
        ( Theme.Status_attention,
          Option.value
            (Drafts.tx_state_label tx.state)
            ~default:(Say.make ~ko:"진행 중" ~en:"Active") )
  in
  Page.Text
    ( Status status,
      Printf.sprintf "  %s %s · %s" (Say.resolve m.lang mode) (Say.resolve m.lang state)
        (one_line tx.body) )

let transmissions (m : Model.t) = function
  | [] -> []
  | txs ->
      let heading = Say.make ~ko:"이 세션의 전송" ~en:"Session transmissions" in
      Page.Text (Heading, Say.resolve m.lang heading) :: List.map (transmission_row m) txs

let draft (m : Model.t) ~keeper =
  let text = (Drafts.draft_for ~keeper m.drafts).text in
  if is_blank text then []
  else
    let heading = Say.make ~ko:"보존 초안" ~en:"Saved Draft" in
    [
      Page.Blank;
      Page.Text (Heading, Say.resolve m.lang heading);
      Page.Text (Body, "  " ^ one_line text);
    ]

let other_drafts (m : Model.t) =
  match Drafts.other_keepers_draft_count m.drafts with
  | 0 -> []
  | count ->
      let words =
        Say.make
          ~ko:(Printf.sprintf "  다른 Keeper 초안 %d건 보존 중" count)
          ~en:(Printf.sprintf "  %d other Keeper draft(s) preserved" count)
      in
      [ Page.Text (Quiet, Say.resolve m.lang words) ]

let rows (m : Model.t) ~keeper =
  let queue, txs = Model.drawer_queue ~keeper m in
  let next = run_next m in
  List.concat
    [
      above_requests m ~keeper queue;
      List.mapi (request_row m ~next) queue.operations;
      transmissions m txs;
      draft m ~keeper;
      other_drafts m;
    ]

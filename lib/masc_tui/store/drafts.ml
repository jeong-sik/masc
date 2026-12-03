open Masc_tui_core
open Masc_tui_protocol

module String_map = Map.Make (String)

type delivery_mode =
  | Mode_direct
  | Mode_follow_up
  | Mode_steer

type tx_state =
  | Queued
  | Sending
  | Pending_processing
  | Confirming_delivery
  | No_operation_record
  | Interrupting
  | Delivered
  | Failed_retryable of { reason : string }

type pending_message = {
  request_id : string;
  keeper : string;
  body : string;
  attachments : Wire_attachment.t list;
  mode : delivery_mode;
  operation_id : string option;
  batch_execution_id : Keeper_chat_operation.Operation_id.t option;
  state : tx_state;
  created_at : Clock.Mono.t;
  updated_at : Clock.Mono.t;
}

type keeper_draft = {
  text : string;
  cursor : int;
  preferred_mode : delivery_mode;
  attachments : Wire_attachment.t list;
  uploading_count : int;
}

type voice_phase =
  | Voice_off
  | Voice_recording of {
      started_at : Clock.Mono.t;
      levels : float list;
      elapsed_s : float;
    }
  | Voice_transcribing
  | Voice_error of string

type voice_capabilities = {
  recorder_available : bool;
  recorder_cmd : string option;
  stt_available : bool;
}

type btw_status =
  | Btw_idle
  | Btw_sending of {
      request_id : string;
      keeper : string;
      prompt : string;
      started_at : Clock.Mono.t;
      last_position : Chat_frame_position.t option;
    }
  | Btw_streaming of {
      request_id : string;
      keeper : string;
      prompt : string;
      buffer : string;
      ownership : Cut_reply.ownership;
      last_position : Chat_frame_position.t option;
    }
  | Btw_answered of { keeper : string; prompt : string; reply : string }
  | Btw_failed of { keeper : string; prompt : string; reason : string }

type popup_context =
  | Slash_command of string
  | Slash_argument of { command : string; query : string }
  | Mention of { start : int; query : string }

type board_attachments = {
  files : Wire_attachment.t list;
  pending_uploads : int list;
}

type t = {
  active_keeper : string option;
  focused : bool;
  by_keeper : keeper_draft String_map.t;
  pending_txs : pending_message list;
  next_request_seq : int;
  voice : voice_phase;
  voice_target_keeper : string option;
  voice_caps : voice_capabilities option;
  btw : btw_status;
  popup_choice : (popup_context * string) option;
  popup_dismissed : bool;
}

let default_keeper_key = "_default"
let max_voice_levels = 32
let max_retained_txs = 64

let empty_keeper_draft =
  {
    text = "";
    cursor = 0;
    preferred_mode = Mode_follow_up;
    attachments = [];
    uploading_count = 0;
  }

let empty =
  {
    active_keeper = None;
    focused = false;
    by_keeper = String_map.empty;
    pending_txs = [];
    next_request_seq = 1;
    voice = Voice_off;
    voice_target_keeper = None;
    voice_caps = None;
    btw = Btw_idle;
    popup_choice = None;
    popup_dismissed = false;
  }

let equal_delivery_mode a b =
  match a, b with
  | Mode_direct, Mode_direct
  | Mode_follow_up, Mode_follow_up
  | Mode_steer, Mode_steer ->
      true
  | Mode_direct, (Mode_follow_up | Mode_steer)
  | Mode_follow_up, (Mode_direct | Mode_steer)
  | Mode_steer, (Mode_direct | Mode_follow_up) ->
      false

let equal_tx_state a b =
  match a, b with
  | Queued, Queued | Sending, Sending | Pending_processing, Pending_processing
  | Confirming_delivery, Confirming_delivery | No_operation_record, No_operation_record
  | Interrupting, Interrupting | Delivered, Delivered -> true
  | Failed_retryable x, Failed_retryable y -> String.equal x.reason y.reason
  | (Queued | Sending | Pending_processing | Confirming_delivery | No_operation_record |
     Interrupting | Delivered | Failed_retryable _),
    (Queued | Sending | Pending_processing | Confirming_delivery | No_operation_record |
     Interrupting | Delivered | Failed_retryable _) -> false

let absence_notice (tx : pending_message) =
  match tx.operation_id with
  | None -> Say.make ~ko:"상태 기록 없음 · 전송 결과 미확인" ~en:"No status record · delivery unconfirmed"
  | Some _ -> Say.make ~ko:"이전에 접수됨 · 현재 상태 기록 없음" ~en:"Previously accepted · no current status record"

let tx_state_label = function
  | Queued -> Masc_tui_ui.Composer.pending_tx_label Tx_queued
  | Sending -> Masc_tui_ui.Composer.pending_tx_label Tx_sending
  | Pending_processing -> Masc_tui_ui.Composer.pending_tx_label Tx_awaiting_turn
  | Confirming_delivery -> Masc_tui_ui.Composer.pending_tx_label Tx_confirming
  | Interrupting -> Masc_tui_ui.Composer.pending_tx_label Tx_interrupting
  | Delivered -> Masc_tui_ui.Composer.pending_tx_label Tx_idle
  | Failed_retryable { reason } ->
      Masc_tui_ui.Composer.pending_tx_label (Tx_failed reason)
  | No_operation_record ->
      Some (Say.make ~ko:"상태 기록 없음" ~en:"No status record")

let target_keeper_key t =
  match t.active_keeper with
  | Some k when not (String.equal (String.trim k) "") -> k
  | Some _ | None -> default_keeper_key

let draft_for ~keeper t =
  match String_map.find_opt keeper t.by_keeper with
  | Some d -> d
  | None -> empty_keeper_draft

let current_draft t = draft_for ~keeper:(target_keeper_key t) t

let clamp_cursor = Masc_tui_core.Text_util.clamp_utf8_cursor
let prev_utf8_boundary = Masc_tui_core.Text_util.prev_utf8_boundary
let next_utf8_boundary = Masc_tui_core.Text_util.next_utf8_boundary

let draft_is_completely_empty (d : keeper_draft) =
  String.equal d.text ""
  && d.attachments = []
  && d.uploading_count <= 0
  && equal_delivery_mode d.preferred_mode Mode_follow_up

let with_keeper_draft ?(reset_popup = true) ~keeper f t =
  let prev = draft_for ~keeper t in
  let next = f prev in
  let by_keeper =
    if draft_is_completely_empty next then String_map.remove keeper t.by_keeper
    else String_map.add keeper next t.by_keeper
  in
  if reset_popup && String.equal keeper (target_keeper_key t) then
    {
      t with
      by_keeper;
      popup_choice = None;
      popup_dismissed = false;
    }
  else { t with by_keeper }

let with_current_draft ?(reset_popup = true) f t =
  with_keeper_draft ~reset_popup ~keeper:(target_keeper_key t) f t
let set_active_keeper name t =
  let trimmed = String.trim name in
  if String.equal trimmed "" then t
  else
    let by_keeper =
      match t.active_keeper with
      | None -> (
          match
            ( String_map.find_opt default_keeper_key t.by_keeper
            , String_map.find_opt trimmed t.by_keeper )
          with
          | Some d, None when not (String.equal d.text "") ->
              t.by_keeper
              |> String_map.remove default_keeper_key
              |> String_map.add trimmed d
          | Some d, Some existing
            when String.equal existing.text "" && not (String.equal d.text "")
            ->
              t.by_keeper
              |> String_map.remove default_keeper_key
              |> String_map.add trimmed d
          | Some _, _ -> String_map.remove default_keeper_key t.by_keeper
          | None, _ -> t.by_keeper)
      | Some _ -> String_map.remove default_keeper_key t.by_keeper
    in
    let voice_target_keeper =
      match t.active_keeper, t.voice_target_keeper with
      | None, Some k when String.equal k default_keeper_key -> Some trimmed
      | (None | Some _), (None | Some _) -> t.voice_target_keeper
    in
    {
      t with
      active_keeper = Some trimmed;
      voice_target_keeper;
      by_keeper;
      popup_choice = None;
      popup_dismissed = false;
    }

let set_focus focused t =
  if Bool.equal t.focused focused then t
  else
    {
      t with
      focused;
      popup_choice = None;
      popup_dismissed = false;
    }
let is_focused t = t.focused

let has_non_empty_draft t =
  let d = current_draft t in
  (not (String.equal d.text "")) || d.attachments <> []

let current_draft_is_multiline t =
  String.contains (current_draft t).text '\n'

let other_keepers_draft_count t =
  let active = target_keeper_key t in
  String_map.fold
    (fun k d acc ->
      if
        (not (String.equal k active))
        && (not (String.equal k default_keeper_key))
        && ((not (String.equal d.text "")) || d.attachments <> [])
      then acc + 1
      else acc)
    t.by_keeper 0

let insert_text_for ~keeper snippet t =
  if String.equal snippet "" then t
  else
    with_keeper_draft ~keeper
      (fun d ->
        let c = clamp_cursor d.text d.cursor in
        let before = String.sub d.text 0 c in
        let after = String.sub d.text c (String.length d.text - c) in
        {
          d with
          text = before ^ snippet ^ after;
          cursor = c + String.length snippet;
        })
      t

let insert_text snippet t =
  insert_text_for ~keeper:(target_keeper_key t) snippet t

let set_current_text text t =
  with_current_draft
    (fun d -> { d with text; cursor = String.length text })
    t

let set_current_text_and_cursor ~text ~cursor t =
  with_current_draft
    (fun d -> { d with text; cursor = clamp_cursor text cursor })
    t

let insert_newline t = insert_text "\n" t

let backspace t =
  with_current_draft
    (fun d ->
      let c = clamp_cursor d.text d.cursor in
      if c <= 0 then
        if String.equal d.text "" && d.attachments <> [] then
          match List.rev d.attachments with
          | _ :: rest -> { d with attachments = List.rev rest }
          | [] -> d
        else d
      else
        let prev = prev_utf8_boundary d.text c in
        let before = String.sub d.text 0 prev in
        let after = String.sub d.text c (String.length d.text - c) in
        { d with text = before ^ after; cursor = prev })
    t

let delete_forward t =
  with_current_draft
    (fun d ->
      let len = String.length d.text in
      let c = clamp_cursor d.text d.cursor in
      if c >= len then d
      else
        let next = next_utf8_boundary d.text c in
        let before = String.sub d.text 0 c in
        let after = String.sub d.text next (len - next) in
        { d with text = before ^ after; cursor = c })
    t

let is_space_char = function ' ' | '\t' | '\n' | '\r' -> true | _ -> false

let kill_word t =
  with_current_draft
    (fun d ->
      let c = clamp_cursor d.text d.cursor in
      if c <= 0 then d
      else
        let rec skip_spaces i =
          if i <= 0 then 0
          else if is_space_char d.text.[i - 1] then skip_spaces (i - 1)
          else i
        in
        let rec skip_word i =
          if i <= 0 then 0
          else if is_space_char d.text.[i - 1] then i
          else skip_word (prev_utf8_boundary d.text i)
        in
        let start = skip_word (skip_spaces c) in
        let before = String.sub d.text 0 start in
        let after = String.sub d.text c (String.length d.text - c) in
        { d with text = before ^ after; cursor = start })
    t

let kill_line_start t =
  with_current_draft
    (fun d ->
      let c = clamp_cursor d.text d.cursor in
      if c <= 0 then d
      else
        let rec find_nl i =
          if i <= 0 then 0
          else if Char.equal d.text.[i - 1] '\n' then i
          else find_nl (i - 1)
        in
        let line_start = find_nl c in
        let start = if line_start = c && c > 0 then prev_utf8_boundary d.text c else line_start in
        let before = String.sub d.text 0 start in
        let after = String.sub d.text c (String.length d.text - c) in
        { d with text = before ^ after; cursor = start })
    t

let move_cursor dir t =
  with_current_draft ~reset_popup:false
    (fun d ->
      let len = String.length d.text in
      let c = clamp_cursor d.text d.cursor in
      let cursor =
        match dir with
        | `Left -> prev_utf8_boundary d.text c
        | `Right -> next_utf8_boundary d.text c
        | `Home -> 0
        | `End -> len
      in
      { d with cursor })
    t

let move_cursor_vertical dir t =
  with_current_draft ~reset_popup:false
    (fun d ->
      let s = d.text in
      let len = String.length s in
      let c = clamp_cursor s d.cursor in
      let line_start i =
        let rec scan k =
          if k <= 0 then 0
          else if Char.equal s.[k - 1] '\n' then k
          else scan (k - 1)
        in
        scan i
      in
      let line_end i =
        let rec scan k =
          if k >= len || Char.equal s.[k] '\n' then k else scan (k + 1)
        in
        scan i
      in
      let cur_start = line_start c in
      let cur_end = line_end c in
      let target_col =
        let rec count_chars i acc =
          if i >= c then acc
          else count_chars (next_utf8_boundary s i) (acc + 1)
        in
        count_chars cur_start 0
      in
      let advance_chars start limit n =
        let rec step i rem =
          if rem <= 0 || i >= limit then i
          else
            let nxt = next_utf8_boundary s i in
            if nxt > limit then i else step nxt (rem - 1)
        in
        step start n
      in
      let cursor =
        match dir with
        | `Up ->
            if cur_start = 0 then 0
            else
              let prev_end = cur_start - 1 in
              let prev_start = line_start prev_end in
              advance_chars prev_start prev_end target_col
        | `Down ->
            if cur_end >= len then len
            else
              let next_start = cur_end + 1 in
              let next_end = line_end next_start in
              advance_chars next_start next_end target_col
      in
      { d with cursor })
    t

let move_cursor_word dir t =
  with_current_draft ~reset_popup:false
    (fun d ->
      let len = String.length d.text in
      let c = clamp_cursor d.text d.cursor in
      let cursor =
        match dir with
        | `Left ->
            let rec skip_ws i =
              if i <= 0 then 0
              else if is_space_char d.text.[i - 1] then skip_ws (i - 1)
              else i
            in
            let rec skip_word i =
              if i <= 0 then 0
              else if is_space_char d.text.[i - 1] then i
              else skip_word (prev_utf8_boundary d.text i)
            in
            skip_word (skip_ws c)
        | `Right ->
            let rec skip_word i =
              if i >= len then len
              else if is_space_char d.text.[i] then i
              else skip_word (next_utf8_boundary d.text i)
            in
            let rec skip_ws i =
              if i >= len then len
              else if is_space_char d.text.[i] then skip_ws (i + 1)
              else i
            in
            skip_ws (skip_word c)
      in
      { d with cursor })
    t

let move_cursor_line dir t =
  with_current_draft ~reset_popup:false
    (fun d ->
      let len = String.length d.text in
      let c = clamp_cursor d.text d.cursor in
      let cursor =
        match dir with
        | `Start ->
            let rec scan i =
              if i <= 0 then 0
              else if Char.equal d.text.[i - 1] '\n' then i
              else scan (i - 1)
            in
            scan c
        | `End ->
            let rec scan i =
              if i >= len then len
              else if Char.equal d.text.[i] '\n' then i
              else scan (i + 1)
            in
            scan c
      in
      { d with cursor })
    t

let clear_current_draft_text t =
  with_current_draft (fun d -> { d with text = ""; cursor = 0 }) t

let clear_current_draft_all t =
  with_current_draft
    (fun d -> { d with text = ""; cursor = 0; attachments = [] })
    t

let set_keeper_draft_slot ~keeper ~text ~cursor ~attachments ~uploading_count t =
  with_keeper_draft ~reset_popup:true ~keeper
    (fun d ->
      {
        d with
        text;
        cursor = clamp_cursor text cursor;
        attachments;
        uploading_count = Int.max 0 uploading_count;
      })
    t

let set_preferred_mode preferred_mode t =
  with_current_draft ~reset_popup:false (fun d -> { d with preferred_mode }) t

let append_unique_attachment att list =
  if List.exists (fun (a : Wire_attachment.t) -> String.equal a.attachment_id att.Wire_attachment.attachment_id) list
  then list
  else list @ [ att ]

let add_attachment ~keeper att t =
  with_keeper_draft ~reset_popup:false ~keeper
    (fun d -> { d with attachments = append_unique_attachment att d.attachments })
    t

let remove_last_attachment t =
  let d = current_draft t in
  match List.rev d.attachments with
  | [] -> (t, None)
  | last :: rest ->
      let next =
        with_current_draft ~reset_popup:false
          (fun cur -> { cur with attachments = List.rev rest })
          t
      in
      (next, Some last)

let remove_attachment_at idx_1based t =
  let d = current_draft t in
  let target = idx_1based - 1 in
  if target < 0 || target >= List.length d.attachments then (t, None)
  else
    let removed = ref None in
    let kept =
      List.filteri
        (fun i a ->
          if Int.equal i target then begin
            removed := Some a;
            false
          end
          else true)
        d.attachments
    in
    let next =
      with_current_draft ~reset_popup:false
        (fun cur -> { cur with attachments = kept })
        t
    in
    (next, !removed)

let clear_attachments t =
  let n = List.length (current_draft t).attachments in
  if n = 0 then (t, 0)
  else
    ( with_current_draft ~reset_popup:false
        (fun cur -> { cur with attachments = [] })
        t
    , n )

let inc_uploading ~keeper t =
  with_keeper_draft ~reset_popup:false ~keeper
    (fun d -> { d with uploading_count = d.uploading_count + 1 })
    t

let dec_uploading ~keeper t =
  with_keeper_draft ~reset_popup:false ~keeper
    (fun d -> { d with uploading_count = Int.max 0 (d.uploading_count - 1) })
    t

let empty_board_attachments = { files = []; pending_uploads = [] }

let begin_board_upload ~upload_id board =
  { board with pending_uploads = upload_id :: board.pending_uploads }

let finish_board_upload ~upload_id result board =
  if not (List.mem upload_id board.pending_uploads) then None
  else
    let pending_uploads = List.filter (fun id -> not (Int.equal id upload_id)) board.pending_uploads in
    let files = match result with
      | Ok attachment -> append_unique_attachment attachment board.files
      | Error _ -> board.files
    in
    Some { files; pending_uploads }

let popup_choice ~context t =
  match t.popup_choice with
  | Some (previous, trigger) when previous = context -> Some trigger
  | Some _ | None -> None

let choose_popup ~context ~trigger t =
  { t with popup_choice = Some (context, trigger); popup_dismissed = false }

let dismiss_popup t = { t with popup_dismissed = true; popup_choice = None }

let process_session_nonce =
  let pid = Unix.getpid () in
  let ms = Int64.of_float (Unix.gettimeofday () *. 1000.0) in
  Printf.sprintf "%d-%Lx" pid ms

let fresh_request_id prefix seq =
  if String.equal prefix "chat" then
    Printf.sprintf "tui-%s-%d" process_session_nonce seq
  else Printf.sprintf "tui-%s-%s-%d" prefix process_session_nonce seq

let append_bounded_tx msg txs =
  (* The retention limit applies only to settled deliveries. Every outstanding
     input, including a failure awaiting operator action, keeps its identity. *)
  let _, kept =
    List.fold_left
      (fun (settled, rows) tx ->
        match tx.state with
        | Delivered when settled >= max_retained_txs -> (settled, rows)
        | Delivered -> (settled + 1, tx :: rows)
        | Queued | Sending | Pending_processing | Confirming_delivery
        | Interrupting | No_operation_record | Failed_retryable _ -> (settled, tx :: rows))
      (0, []) (List.rev txs)
  in
  kept @ [msg]

let enqueue_submission ~now ~keeper ~mode t =
  let d = draft_for ~keeper t in
  if d.uploading_count > 0 then None
  else if String.equal (String.trim d.text) "" && d.attachments = [] then None
  else
    let request_id = fresh_request_id "chat" t.next_request_seq in
    let next_seq =
      if t.next_request_seq = Int.max_int then 1 else t.next_request_seq + 1
    in
    let msg : pending_message =
      {
        request_id;
        keeper;
        body = d.text;
        attachments = d.attachments;
        mode;
        operation_id = None;
        batch_execution_id = None;
        state = Queued;
        created_at = now;
        updated_at = now;
      }
    in
    let cleared = { d with text = ""; cursor = 0; attachments = [] } in
    let by_keeper =
      if draft_is_completely_empty cleared then String_map.remove keeper t.by_keeper
      else String_map.add keeper cleared t.by_keeper
    in
    let pending_txs = append_bounded_tx msg t.pending_txs in
    Some
      ( {
          t with
          by_keeper;
          pending_txs;
          next_request_seq = next_seq;
          popup_choice = None;
          popup_dismissed = false;
        }
      , msg )

let is_terminal_tx_state = function
  | Delivered | Failed_retryable _ -> true
  | Queued | Sending | Pending_processing | Confirming_delivery | No_operation_record | Interrupting
    ->
      false

let update_tx ~request_id f t =
  let pending_txs =
    List.map
      (fun (m : pending_message) ->
        if String.equal m.request_id request_id then f m else m)
      t.pending_txs
  in
  { t with pending_txs }

let note_batch_execution ~request_id execution_id =
  update_tx ~request_id (fun tx ->
    match tx.batch_execution_id with
    | Some _ -> tx
    | None -> { tx with batch_execution_id = Some execution_id })

let mark_sending ~now ~request_id t =
  update_tx ~request_id
    (fun m ->
      if is_terminal_tx_state m.state then m
      else { m with state = Sending; updated_at = now })
    t

let apply_queued_receipt ~now ~operation_id m =
  match m.state with
  | Sending | Queued | Confirming_delivery | No_operation_record ->
      let operation_id =
        match operation_id with Some _ -> operation_id | None -> m.operation_id
      in
      { m with operation_id; state = Queued; updated_at = now }
  | Pending_processing | Interrupting | Delivered | Failed_retryable _ -> m

let mark_queued ~now ~request_id ~operation_id t =
  update_tx ~request_id (apply_queued_receipt ~now ~operation_id) t

let recover_queued_operations ~now ~requested_at ~keeper ~is_queued t =
  let eligible (tx : pending_message) =
    tx.state = No_operation_record && String.equal tx.keeper keeper
    && Clock.Mono.compare requested_at tx.updated_at >= 0
  in
  let recover tx =
    if eligible tx then
      let id = Option.value tx.operation_id ~default:tx.request_id in
      if is_queued id then apply_queued_receipt ~now ~operation_id:(Some id) tx else tx
    else tx
  in
  if List.exists eligible t.pending_txs then
    { t with pending_txs = List.map recover t.pending_txs }
  else t

let mark_accepted ~now ~request_id ~operation_id t =
  update_tx ~request_id
    (fun m ->
      if is_terminal_tx_state m.state then m
      else
        let op =
          match operation_id with Some _ as x -> x | None -> m.operation_id
        in
        let next_state =
          match m.state with
          | Interrupting -> Interrupting
          | Queued | Sending | Pending_processing | Confirming_delivery | No_operation_record
          | Delivered | Failed_retryable _ ->
              Pending_processing
        in
        { m with operation_id = op; state = next_state; updated_at = now })
    t

let mark_operation_absent ~now ~requested_at ~keeper ~operation_id t =
  let pending_txs = List.map (fun (m : pending_message) ->
    let id = Option.value m.operation_id ~default:m.request_id in
    if String.equal keeper m.keeper && String.equal id operation_id &&
       Clock.Mono.compare requested_at m.updated_at >= 0 && not (is_terminal_tx_state m.state)
    then { m with state = No_operation_record; updated_at = now }
    else m) t.pending_txs in
  { t with pending_txs }

let mark_confirming ~now ~request_id t =
  update_tx ~request_id
    (fun m ->
      if is_terminal_tx_state m.state || m.state = No_operation_record then m
      else
        {
          m with
          state = Confirming_delivery;
          updated_at = now;
        })
    t

let matches_operation ~keeper ~operation_id (m : pending_message) =
  String.equal m.keeper keeper
  && (String.equal m.request_id operation_id
     || Option.equal String.equal m.operation_id (Some operation_id))

let set_operation_interrupting ~now ~keeper ~operation_id ~interrupting t =
  let pending_txs =
    List.map
      (fun (m : pending_message) ->
        if matches_operation ~keeper ~operation_id m then
          match interrupting, m.state with
          | true, (Sending | Pending_processing) ->
              { m with state = Interrupting; updated_at = now }
          | false, Interrupting ->
              let state =
                if Option.is_some m.operation_id then Pending_processing
                else Sending
              in
              { m with state; updated_at = now }
          | false, (Sending | Pending_processing)
          | true, Interrupting
          | _, (Queued | Confirming_delivery | Delivered | No_operation_record | Failed_retryable _) ->
              m
        else m)
      t.pending_txs
  in
  { t with pending_txs }

let is_operation_interrupting ~keeper ~operation_id t =
  List.exists
    (fun (m : pending_message) ->
      equal_tx_state m.state Interrupting && matches_operation ~keeper ~operation_id m)
    t.pending_txs

let downgrade_mode_to_follow_up ~request_id t =
  update_tx ~request_id
    (fun m ->
      match m.mode with
      | Mode_steer -> { m with mode = Mode_follow_up }
      | Mode_direct | Mode_follow_up -> m)
    t

let mark_delivered ~now ~request_id ~keeper ~body t =
  let pending_txs =
    List.map
      (fun (m : pending_message) ->
        if
          String.equal m.request_id request_id
          && String.equal m.keeper keeper
          && String.equal m.body body
        then { m with state = Delivered; updated_at = now }
        else m)
      t.pending_txs
  in
  { t with pending_txs }

let mark_failed_retryable ~now ~request_id ~reason t =
  update_tx ~request_id
    (fun m ->
      match m.state with
      | Delivered -> m
      | Queued
      | Sending
      | Pending_processing
      | Confirming_delivery
      | Interrupting
      | No_operation_record
      | Failed_retryable _ ->
          { m with state = Failed_retryable { reason }; updated_at = now })
    t

let remove_tx ~request_id t =
  let pending_txs =
    List.filter
      (fun (m : pending_message) -> not (String.equal m.request_id request_id))
      t.pending_txs
  in
  { t with pending_txs }

let dismiss_notices_for_keeper ~keeper t =
  let removed = ref 0 in
  let pending_txs =
    List.filter
      (fun (m : pending_message) ->
        if String.equal m.keeper keeper then
          match m.state with
          | No_operation_record | Failed_retryable _ ->
              incr removed;
              false
          | Queued
          | Sending
          | Pending_processing
          | Confirming_delivery
          | Interrupting
          | Delivered ->
              true
        else true)
      t.pending_txs
  in
  ({ t with pending_txs }, !removed)

let active_tx_priority = function
  | Interrupting -> Some 0
  | Pending_processing -> Some 1
  | Sending -> Some 2
  | Confirming_delivery -> Some 3
  | Queued -> Some 4
  | Delivered | No_operation_record | Failed_retryable _ -> None

let pending_txs_for_keeper ~keeper t =
  List.filter
    (fun (m : pending_message) -> String.equal m.keeper keeper)
    t.pending_txs

let active_tx_for_keeper ~keeper t =
  let keeper_txs = pending_txs_for_keeper ~keeper t in
  List.fold_left
    (fun best (m : pending_message) ->
      match active_tx_priority m.state with
      | None -> best
      | Some prio -> (
          match best with
          | None -> Some (prio, m)
          | Some (best_prio, _) ->
              (* Strict [<] keeps the oldest tx when priorities tie. *)
              if prio < best_prio then Some (prio, m) else best))
    None keeper_txs
  |> Option.map snd

let has_active_tx_for ~keeper t =
  Option.is_some (active_tx_for_keeper ~keeper t)

let has_unreconciled_tx_for ~keeper t =
  List.exists
    (fun (m : pending_message) ->
      String.equal m.keeper keeper
      &&
      match m.state with
      | Delivered -> false
      | Queued
      | Sending
      | Pending_processing
      | Confirming_delivery
      | Interrupting
      | No_operation_record | Failed_retryable _ ->
          true)
    t.pending_txs

let queued_count_for_keeper ~keeper t =
  List.fold_left
    (fun acc (m : pending_message) ->
      if String.equal m.keeper keeper then
        match m.state with
        | Queued -> acc + 1
        | Sending
        | Pending_processing
        | Confirming_delivery
        | Interrupting
        | Delivered
        | No_operation_record | Failed_retryable _ ->
            acc
      else acc)
    0 t.pending_txs

let tx_position_for_keeper ~keeper ~request_id t =
  let keeper_txs = pending_txs_for_keeper ~keeper t in
  let rec find idx = function
    | [] -> None
    | (m : pending_message) :: rest ->
        if String.equal m.request_id request_id then Some idx
        else find (idx + 1) rest
  in
  find 0 keeper_txs

let is_voice_active t =
  match t.voice with
  | Voice_off | Voice_error _ -> false
  | Voice_recording _ | Voice_transcribing -> true

let voice_start_recording ~now t =
  {
    t with
    voice = Voice_recording { started_at = now; levels = []; elapsed_s = 0.0 };
    voice_target_keeper = Some (target_keeper_key t);
  }

let voice_push_level level t =
  match t.voice with
  | Voice_recording rec_state ->
      let clamped = Float.max 0.0 (Float.min 1.0 level) in
      let levels = List.take max_voice_levels (clamped :: rec_state.levels) in
      { t with voice = Voice_recording { rec_state with levels } }
  | Voice_off | Voice_transcribing | Voice_error _ -> t

let voice_tick_elapsed ~now t =
  match t.voice with
  | Voice_recording rec_state ->
      let elapsed_s =
        Float.max 0.0 (Clock.Mono.seconds_since now ~since:rec_state.started_at)
      in
      { t with voice = Voice_recording { rec_state with elapsed_s } }
  | Voice_off | Voice_transcribing | Voice_error _ -> t

let voice_set_transcribing t =
  let voice_target_keeper =
    match t.voice_target_keeper with
    | Some _ as target -> target
    | None -> Some (target_keeper_key t)
  in
  { t with voice = Voice_transcribing; voice_target_keeper }

let voice_set_off t = { t with voice = Voice_off; voice_target_keeper = None }

let voice_set_error msg t =
  { t with voice = Voice_error msg; voice_target_keeper = None }

let voice_apply_transcript text t =
  let trimmed = String.trim text in
  let target =
    match t.voice_target_keeper with
    | Some keeper -> keeper
    | None -> target_keeper_key t
  in
  let t' = { t with voice = Voice_off; voice_target_keeper = None } in
  if String.equal trimmed "" then t'
  else
    let current = draft_for ~keeper:target t' in
    let prefix =
      if String.equal (String.trim current.text) "" then "" else " "
    in
    insert_text_for ~keeper:target (prefix ^ trimmed) t'

let set_voice_capabilities caps t = { t with voice_caps = Some caps }

let start_btw ~now ~keeper ~prompt t =
  let request_id = fresh_request_id "btw" t.next_request_seq in
  let next_seq =
    if t.next_request_seq = Int.max_int then 1 else t.next_request_seq + 1
  in
  let btw =
    Btw_sending { request_id; keeper; prompt; started_at = now; last_position = None }
  in
  ({ t with btw; next_request_seq = next_seq }, request_id)

let reset_btw_run ~request_id t =
  match t.btw with
  | Btw_streaming s when String.equal s.request_id request_id ->
      {
        t with
        btw =
          Btw_streaming
            { s with buffer = ""; ownership = Cut_reply.fresh_ownership };
      }
  | Btw_sending _ | Btw_streaming _ | Btw_idle | Btw_answered _ | Btw_failed _
    ->
      t

let retire_btw_attempt ~request_id t =
  match t.btw with
  | Btw_streaming s when String.equal s.request_id request_id ->
      {
        t with
        btw =
          Btw_streaming
            {
              s with
              buffer = "";
              ownership = Cut_reply.retire_attempt s.ownership;
            };
      }
  | Btw_sending _ | Btw_streaming _ | Btw_idle | Btw_answered _ | Btw_failed _
    ->
      t

(* The watermark of the last frame the [/btw] path applied. Resume re-sends
   from the seq it names, so a delta already applied would be appended twice. *)
let btw_last_position ~request_id t =
  match t.btw with
  | Btw_sending { request_id = id; last_position; _ }
  | Btw_streaming { request_id = id; last_position; _ } ->
      if String.equal id request_id then last_position else None
  | Btw_idle | Btw_answered _ | Btw_failed _ -> None

let btw_already_applied ~request_id ~position t =
  match position, btw_last_position ~request_id t with
  | Some position, Some last -> Chat_frame_position.compare position last <= 0
  | Some _, None | None, (Some _ | None) -> false

let record_btw_position ~request_id ~position t =
  match position with
  | None -> t
  | Some _ when btw_already_applied ~request_id ~position t -> t
  | Some position -> (
      match t.btw with
      | Btw_sending x when String.equal x.request_id request_id ->
          { t with btw = Btw_sending { x with last_position = Some position } }
      | Btw_streaming x when String.equal x.request_id request_id ->
          { t with btw = Btw_streaming { x with last_position = Some position } }
      | Btw_sending _ | Btw_streaming _ | Btw_idle | Btw_answered _ | Btw_failed _ -> t)

let append_btw_delta ?(owner = Wire_chat_journal.Unobserved_scope None)
    ~request_id ~delta t =
  match t.btw with
  | Btw_sending s when String.equal s.request_id request_id -> (
      match Cut_reply.admit Cut_reply.fresh_ownership owner with
      | Cut_reply.Append ownership ->
          {
            t with
            btw =
              Btw_streaming
                {
                  request_id = s.request_id;
                  keeper = s.keeper;
                  prompt = s.prompt;
                  buffer = delta;
                  ownership;
                  last_position = s.last_position;
                };
          }
      | Cut_reply.Drop -> t)
  | Btw_streaming s when String.equal s.request_id request_id -> (
      match Cut_reply.admit s.ownership owner with
      | Cut_reply.Append ownership ->
          {
            t with
            btw = Btw_streaming { s with buffer = s.buffer ^ delta; ownership };
          }
      | Cut_reply.Drop -> t)
  | Btw_sending _ | Btw_streaming _ | Btw_idle | Btw_answered _ | Btw_failed _
    ->
      t

let set_btw_reply ~request_id ~reply t =
  if String.equal (String.trim reply) "" then t
  else
    match t.btw with
    | Btw_sending s when String.equal s.request_id request_id ->
        { t with btw = Btw_streaming
            { request_id; keeper = s.keeper; prompt = s.prompt; buffer = reply
            ; ownership = Cut_reply.fresh_ownership; last_position = s.last_position } }
    | Btw_streaming s when String.equal s.request_id request_id ->
        { t with btw = Btw_streaming { s with buffer = reply } }
    | Btw_sending _ | Btw_streaming _ | Btw_idle | Btw_answered _ | Btw_failed _ -> t

let finish_btw ~request_id ~reply t =
  match t.btw with
  | Btw_sending s when String.equal s.request_id request_id ->
      {
        t with
        btw = Btw_answered { keeper = s.keeper; prompt = s.prompt; reply };
      }
  | Btw_streaming s when String.equal s.request_id request_id ->
      let final_reply =
        if String.equal (String.trim reply) "" then s.buffer else reply
      in
      {
        t with
        btw =
          Btw_answered
            { keeper = s.keeper; prompt = s.prompt; reply = final_reply };
      }
  | Btw_sending _ | Btw_streaming _ | Btw_idle | Btw_answered _ | Btw_failed _
    ->
      t

let finish_btw_buffered ~request_id t =
  match t.btw with
  | Btw_streaming s when String.equal s.request_id request_id ->
      if not (String.equal (String.trim s.buffer) "") then
        {
          t with
          btw =
            Btw_answered
              { keeper = s.keeper; prompt = s.prompt; reply = s.buffer };
        }
      else
        {
          t with
          btw =
            Btw_failed
              {
                keeper = s.keeper;
                prompt = s.prompt;
                reason = "Operation finished with an empty response";
              };
        }
  | Btw_sending s when String.equal s.request_id request_id ->
      {
        t with
        btw =
          Btw_failed
            {
              keeper = s.keeper;
              prompt = s.prompt;
              reason = "Operation finished before any response";
            };
      }
  | Btw_sending _ | Btw_streaming _ | Btw_idle | Btw_answered _ | Btw_failed _
    ->
      t

let fail_btw ~request_id ~reason t =
  match t.btw with
  | Btw_sending s when String.equal s.request_id request_id ->
      {
        t with
        btw = Btw_failed { keeper = s.keeper; prompt = s.prompt; reason };
      }
  | Btw_streaming s when String.equal s.request_id request_id ->
      {
        t with
        btw = Btw_failed { keeper = s.keeper; prompt = s.prompt; reason };
      }
  | Btw_sending _ | Btw_streaming _ | Btw_idle | Btw_answered _ | Btw_failed _
    ->
      t

let clear_btw t = { t with btw = Btw_idle }

let detach_streams ~now t =
  let t =
    List.fold_left
      (fun acc (tx : pending_message) ->
        match tx.state with
        | Queued | Sending | Pending_processing | Interrupting ->
            mark_confirming ~now ~request_id:tx.request_id acc
        | Confirming_delivery | No_operation_record | Delivered | Failed_retryable _ -> acc)
      t t.pending_txs
  in
  match t.btw with
  | Btw_sending { request_id; _ } | Btw_streaming { request_id; _ } ->
      fail_btw ~request_id
        ~reason:"the server connection changed before the answer finished" t
  | Btw_idle | Btw_answered _ | Btw_failed _ -> t

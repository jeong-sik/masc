open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
module W = Wire_personal_memory
module S = Personal_memory_store

type row = {
  style : Style.t;
  indent : int;
      (** Cells from the left edge. It is a position, not spaces in [text]:
          [Ops_common.put_line] trims a line's leading spaces. *)
  text : string;
}

let row ?(indent = 0) style text = { style; indent; text }

(* Every line of a wrapped value after the first starts here. No first line
   starts this far in. *)
let continuation_indent = 6

(* One value on as many lines as it needs. Its own line breaks are folded
   first, and its later lines stand apart from any line the screen starts:
   text a person, a connector or a model wrote cannot draw a line that reads
   as one of the screen's. *)
let wrapped ~width ?(indent = 0) style text =
  Memory_lineage.wrap_full_lines
    ~max_cells:(Int.max 1 (width - continuation_indent))
    (Memory_lineage.sanitize_single_line text)
  |> List.mapi (fun index line ->
         row
           ~indent:(if index = 0 then indent else continuation_indent)
           style line)

let attention theme = Typography.status theme Theme.Status_attention
let critical theme = Typography.status theme Theme.Status_critical

let named name id =
  match name with
  | None -> id
  | Some name -> name ^ " (" ^ id ^ ")"

let account_label model (fact : W.fact) =
  Ops_common.say model ~ko:"Discord 사용자 " ~en:"Discord user "
  ^ named fact.account_name fact.account_id

let conversation_label model (fact : W.fact) =
  let say = Ops_common.say model in
  let place =
    match fact.guild_id with
    | None -> say ~ko:"길드 없음" ~en:"No guild"
    | Some guild ->
        say ~ko:"길드 " ~en:"Guild " ^ named fact.server_name guild
  in
  place
  ^ say ~ko:" · 채널 " ~en:" · channel "
  ^ named fact.channel_name fact.channel_id

let instant (model : Model.t) at =
  Memory_lineage.format_instant ~tz_offset_sec:model.tz_offset_sec
    ~now:model.freshness.last_wall_unix at

(* Rows that do not fit end in a line that says so, never in silence. *)
let cut model ~theme ~height rows =
  if List.length rows <= height then rows
  else if height <= 0 then []
  else
    List.take (height - 1) rows
    @ [ row (attention theme)
          (Ops_common.say model ~ko:"… 아래가 잘렸어요. 터미널을 키우세요"
             ~en:"… Cut off. Enlarge the terminal")
      ]

(* ---------- The list ---------- *)

let chosen_rows model ~theme ~width (fact : W.fact) =
  let say = Ops_common.say model in
  (* The marker takes two of the first line's cells. *)
  let claim =
    wrapped ~width:(width - 2) (Typography.anchor theme) fact.claim
    |> List.mapi (fun index line ->
           if index = 0 then { line with text = "› " ^ line.text } else line)
  in
  let detail = wrapped ~width ~indent:4 (Typography.structure theme) in
  claim
  @ detail ("memory_id " ^ fact.memory_id)
  @ detail (conversation_label model fact)
  @ detail
      (say ~ko:"처음 " ~en:"First seen "
      ^ instant model fact.first_seen
      ^ say ~ko:" · 마지막 " ~en:" · last "
      ^ instant model fact.last_seen)
  @ detail
      (say ~ko:"근거 메시지 " ~en:"Evidence messages "
      ^ String.concat ", " fact.evidence_message_ids)

(* The whole list in the server's order, with a heading wherever the account
   changes, and the span the chosen fact takes in it. *)
let list_rows model ~theme ~width ~cursor (facts : W.fact list) =
  let add (account, reversed, count, chosen) (fact : W.fact) =
    let heading =
      if Option.equal String.equal account (Some fact.account_id) then []
      else [ row (Typography.accent theme) (account_label model fact) ]
    in
    let is_chosen = Option.equal String.equal cursor (Some fact.memory_id) in
    let block =
      if is_chosen then chosen_rows model ~theme ~width fact
      else
        [ row ~indent:2 (Typography.primary theme)
            (Memory_lineage.sanitize_single_line fact.claim)
        ]
    in
    let first = count + List.length heading in
    let stop = first + List.length block in
    ( Some fact.account_id
    , List.rev_append block (List.rev_append heading reversed)
    , stop
    , if is_chosen then Some (first, stop) else chosen )
  in
  let _, reversed, _, chosen = List.fold_left add (None, [], 0, None) facts in
  (List.rev reversed, chosen)

(* Keep the chosen fact on screen. One taller than the space starts at the
   top and says it is cut. *)
let window model ~theme ~height (rows, chosen) =
  if height <= 0 then []
  else
    match chosen with
    | None -> List.take height rows
    | Some (first, stop) ->
        let start = Int.max 0 (Int.min first (stop - height)) in
        let shown = List.drop start rows in
        if stop - start > height then cut model ~theme ~height shown
        else List.take height shown

(* ---------- What the read said ---------- *)

let failure_rows model ~theme ~width (failure : W.read_failure) =
  let say = Ops_common.say model in
  let refused = wrapped ~width (attention theme) in
  let failed = wrapped ~width (critical theme) in
  match failure with
  | W.Refused W.Not_authenticated ->
      refused
        (say ~ko:"거절 · 인증이 필요해요 (HTTP 401)"
           ~en:"Refused · authentication required (HTTP 401)")
  | W.Refused W.Not_permitted ->
      refused
        (say ~ko:"거절 · 개인 기억을 볼 권한이 없어요 (HTTP 403)"
           ~en:"Refused · not permitted to read personal memory (HTTP 403)")
  | W.Refused W.Rate_limited ->
      refused
        (say ~ko:"거절 · 요청이 너무 많아요 (HTTP 429)"
           ~en:"Refused · too many requests (HTTP 429)")
  | W.Http_status status ->
      failed
        (say ~ko:"읽기 실패 · HTTP " ~en:"Read failed · HTTP "
        ^ string_of_int status)
  | W.Unreachable error ->
      failed
        (say ~ko:"읽기 실패 · " ~en:"Read failed · "
        ^ Say.resolve model.lang
            (Msg.http_error_summary (Msg.Transport error)))
  | W.Unreadable_answer detail ->
      failed
        (say ~ko:"읽기 실패 · 답을 해석하지 못했어요 · "
           ~en:"Read failed · the answer could not be decoded · "
        ^ detail)

(* The rows above the list, and the list itself. Only a loaded snapshot with
   facts has one. *)
let listing_rows model ~theme ~width (view : S.view) =
  let say = Ops_common.say model in
  let quiet text = wrapped ~width (Typography.structure theme) text in
  let nothing = ([], None) in
  match view.listing with
  | S.Awaiting_recovery (W.Snapshot_pending { commit_seq; revision }) ->
      ( wrapped ~width (attention theme)
          (Printf.sprintf
             (match model.Model.lang with
              | Say.Lang_ko -> "저널 %d에 철회가 기록됐어요. 스냅샷 버전 %d 복구 후 r로 다시 읽으세요"
              | Say.Lang_en -> "Retraction committed at %d. Read again with r after snapshot revision %d is restored")
             commit_seq revision)
      , nothing )
  | S.Awaiting_recovery W.Append_unconfirmed ->
      ( wrapped ~width (attention theme)
          (say ~ko:"철회 여부를 확인하지 못했어요. 복구 후 저널을 확인하고 r로 다시 읽으세요"
             ~en:"Retraction unconfirmed. Check the journal after recovery and press r to read again")
      , nothing )
  | S.Reading ->
      (quiet (say ~ko:"개인 기억을 읽는 중…" ~en:"Reading personal memory…"), nothing)
  | S.Not_sent reason ->
      ( wrapped ~width (attention theme)
          (say ~ko:"요청하지 않았어요 · " ~en:"Not requested · "
          ^ Say.resolve model.lang (Rbac.deny_reason_say reason))
      , nothing )
  | S.Failed failure -> (failure_rows model ~theme ~width failure, nothing)
  | S.Loaded W.No_snapshot ->
      ( quiet
          (say ~ko:"이 Keeper 에는 아직 Memory snapshot 이 없어요"
             ~en:"This Keeper has no Memory snapshot yet")
      , nothing )
  | S.Loaded (W.Snapshot { revision; facts = [] }) ->
      ( quiet
          (say ~ko:"개인 기억 fact 가 없어요 · revision "
             ~en:"No personal-memory facts · revision "
          ^ string_of_int revision)
      , nothing )
  | S.Loaded (W.Snapshot { revision; facts }) ->
      let accounts =
        List.map (fun (fact : W.fact) -> fact.account_id) facts
        |> List.sort_uniq String.compare
        |> List.length
      in
      let summary =
        quiet
          (Printf.sprintf
             (match model.lang with
             | Say.Lang_ko -> "revision %d · 계정 %d개 · fact %d개"
             | Say.Lang_en -> "revision %d · accounts %d · facts %d")
             revision accounts (List.length facts))
      in
      let gone =
        match (view.cursor, S.selection_index view) with
        | Some _, None ->
            wrapped ~width (attention theme)
              (say ~ko:"고른 fact 가 목록에서 빠졌어요. ↑↓ 로 다시 고르세요"
                 ~en:"The chosen fact left the list. Choose again with ↑↓")
        | Some _, Some _ | None, (Some _ | None) -> []
      in
      ( summary @ gone
      , list_rows model ~theme ~width ~cursor:view.cursor facts )

(* ---------- The retraction ---------- *)

let confirmation_rows model ~theme ~width (confirmation : S.confirmation) =
  let say = Ops_common.say model in
  let fact = confirmation.fact in
  let line style text = wrapped ~width style text in
  (* The id, the account and the reason come before the claim: a short screen
     cuts the claim's tail, not what is being sent. *)
  line (attention theme)
    (say ~ko:"이 개인 기억 fact 하나를 철회할까요?"
       ~en:"Retract this one personal-memory fact?")
  @ line (Typography.primary theme) ("memory_id " ^ fact.memory_id)
  @ line (Typography.primary theme) (account_label model fact)
  @ line (Typography.structure theme) (conversation_label model fact)
  @ line (Typography.anchor theme)
      (say ~ko:"사유 › " ~en:"Reason › " ^ confirmation.reason_input ^ "▏")
  @ line (Typography.structure theme)
      (say ~ko:"Enter 보내기 · Esc 취소 · Ctrl+U 사유 지우기"
         ~en:"Enter send · Esc cancel · Ctrl+U clear the reason")
  @ line (Typography.structure theme) "claim"
  @ wrapped ~width ~indent:2 (Typography.primary theme) fact.claim

let not_taken_label model : W.not_taken -> string = function
  | W.Keeper_not_registered ->
      Ops_common.say model ~ko:"등록된 Keeper 가 아니에요"
        ~en:"The Keeper is not registered"
  | W.No_writer_in_process ->
      Ops_common.say model ~ko:"이 서버 프로세스에는 Memory writer 가 없어요"
        ~en:"This server process runs no Memory writer"

let unconfirmed_label model : W.unconfirmed -> string = function
  | W.No_answer error ->
      Say.resolve model.Model.lang
        (Msg.http_error_summary (Msg.Transport error))
  | W.Unexpected_status status -> "HTTP " ^ string_of_int status
  | W.Unreadable_receipt detail ->
      Ops_common.say model ~ko:"영수증을 해석하지 못했어요 · "
        ~en:"The receipt could not be decoded · "
      ^ detail
  | W.Unsettled_write code ->
      Ops_common.say model ~ko:"Memory writer 답 · " ~en:"The Memory writer said · "
      ^ code

(* What the list shows says nothing about which request changed it, so these
   report the list and no outcome. *)
let read_back_label model : S.read_back -> string = function
  | S.Still_listed ->
      Ops_common.say model ~ko:"지금 목록에는 아직 있어요"
        ~en:"The list still holds it"
  | S.No_longer_listed ->
      Ops_common.say model ~ko:"지금 목록에는 없어요"
        ~en:"The list no longer holds it"
  | S.Not_read ->
      Ops_common.say model ~ko:"목록을 아직 다시 읽지 못했어요"
        ~en:"The list has not been read again"

let outcome_rows model ~theme ~width (view : S.view) ~memory_id
    (outcome : W.retraction_outcome) =
  let say = Ops_common.say model in
  let line style text = wrapped ~width style text in
  let answer =
    match outcome with
    | W.Recovery_required wait ->
        (match view.listing, wait with
         | S.Awaiting_recovery _, _ -> []
         | (S.Reading | S.Not_sent _ | S.Failed _ | S.Loaded _), W.Snapshot_pending _ ->
             line (attention theme)
               (say ~ko:"철회가 저널에 기록됐어요" ~en:"Retraction committed in the journal")
         | (S.Reading | S.Not_sent _ | S.Failed _ | S.Loaded _), W.Append_unconfirmed ->
             line (attention theme)
               (say ~ko:"철회 결과는 저널에서 확인해야 합니다" ~en:"Verify the retraction in the journal"))
    | W.Retracted { revision; removed_memory_ids; support_invalidations } ->
        line
          (Typography.status theme Theme.Status_ok)
          (Printf.sprintf
             (match model.Model.lang with
             | Say.Lang_ko ->
                 "철회했어요 · revision %d · 빠진 fact %d개 · 근거를 잃은 fact %d개"
             | Say.Lang_en ->
                 "Retracted · revision %d · removed %d · lost support %d")
             revision
             (List.length removed_memory_ids)
             (List.length support_invalidations))
    | W.Not_current ->
        line (attention theme)
          (say ~ko:"서버 답: Memory 에 지금 없는 fact 예요 (not_current)"
             ~en:"Server answer: not a current fact (not_current)")
    | W.Rejected status ->
        line (critical theme)
          (say ~ko:"서버가 거절했어요. 쓰지 않았어요 · HTTP "
             ~en:"The server refused. Nothing written · HTTP "
          ^ string_of_int status)
    | W.Not_taken why ->
        line (critical theme)
          (say ~ko:"Memory writer 가 받지 않았어요. 쓰지 않았어요 · "
             ~en:"No Memory writer took it. Nothing written · "
          ^ not_taken_label model why)
    | W.Unconfirmed why ->
        line (attention theme)
          (say ~ko:"결과 미확인 · " ~en:"Outcome unknown · "
          ^ unconfirmed_label model why)
        @ line (attention theme)
            (read_back_label model (S.read_back ~memory_id view))
  in
  answer @ line (Typography.structure theme) ("memory_id " ^ memory_id)

(* A view opened after the sending one was closed shows no retraction of its
   own, and no confirmation opens until the answer arrives. *)
let waiting_rows model ~theme ~width (view : S.view) =
  match view.retraction with
  | S.Sending _ | S.Confirming _ -> []
  | S.Idle | S.Withdrawn | S.Answered _ ->
      if S.has_unanswered model.Model.personal_memory then
        wrapped ~width (attention theme)
          (Ops_common.say model
             ~ko:"앞서 보낸 철회의 답을 기다려요. 답이 올 때까지 새로 철회할 수 없어요"
             ~en:"An earlier retraction is waiting for its answer. No new one \
                  can start until it arrives")
      else []

let retraction_rows model ~theme ~width (view : S.view) =
  let say = Ops_common.say model in
  match view.retraction with
  | S.Idle | S.Confirming _ -> []
  | S.Withdrawn ->
      wrapped ~width (attention theme)
        (say ~ko:"확인을 거뒀어요. 이 확인은 보내지 않았어요"
           ~en:"The confirmation was dropped. It was not sent")
  | S.Sending request ->
      wrapped ~width (attention theme)
        (say ~ko:"철회 요청을 보냈고 답을 기다려요 · "
           ~en:"Retraction sent, waiting for the answer · "
        ^ request.memory_id)
  | S.Answered { memory_id; outcome } ->
      outcome_rows model ~theme ~width view ~memory_id outcome

(* ---------- The screen ---------- *)

let body_rows model ~theme ~width ~height (view : S.view) =
  match view.retraction with
  | S.Confirming confirmation ->
      cut model ~theme ~height
        (confirmation_rows model ~theme ~width confirmation)
  | S.Idle | S.Withdrawn | S.Sending _ | S.Answered _ ->
      let keys =
        wrapped ~width (Typography.structure theme)
          (Ops_common.say model
             ~ko:"↑↓ 선택 · o 브라우저에서 엽서 열기 · c/Enter 철회 · r 다시 읽기 · E/Esc 닫기"
             ~en:"↑↓ select · o open postcard in browser · c/Enter retract · r read again · E/Esc close")
      in
      let heading, list = listing_rows model ~theme ~width view in
      let head =
        cut model ~theme ~height
          (keys
          @ waiting_rows model ~theme ~width view
          @ retraction_rows model ~theme ~width view
          @ heading)
      in
      head @ window model ~theme ~height:(height - List.length head) list

let draw grid ~(rect : Rect.t) ~(theme : Theme.t) ~(model : Model.t)
    ~(view : S.view) =
  let area = Card.pad_inner ~pad_x:(Ops_common.pad_x_for ~model rect) rect in
  if not (Rect.is_empty area) then begin
    let width = area.w in
    let title =
      wrapped ~width (Typography.anchor theme)
        (Ops_common.say model ~ko:"개인 기억 · @" ~en:"Personal memory · @"
        ^ view.keeper)
    in
    let height = Int.max 0 (area.h - List.length title) in
    title @ body_rows model ~theme ~width ~height view
    |> List.take area.h
    |> List.iteri (fun offset line ->
           ignore
             (Ops_common.put_line ~clip:area grid ~x:(area.x + line.indent)
                ~y:(area.y + offset)
                ~max_w:(Int.max 0 (area.w - line.indent))
                ~style:line.style line.text
               : int))
  end

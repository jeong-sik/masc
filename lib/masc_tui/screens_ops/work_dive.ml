open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let task_label_width = 10
let verdict_label_width = 14

let draw_verdict pen (row : Rect.t)
    ({ state; actor; detail } : Wire_verification.review_observation) =
  let { Work_dive_card.grid; theme; model } = pen in
  let glyph, tone, label = Ops_common.review_state_badge state in
  Ops_common.draw_kv_row grid ~rect:row ~y:row.y ~theme
    ~bg:(Work_dive_card.background pen) ~label_w:verdict_label_width
    ~key:(Work_dive_card.say pen ~ko:"검증자 판정" ~en:"Verifier")
    ~value:
      (Printf.sprintf "%s %s (%s) · %s" (Glyph.to_utf8 glyph)
         (Say.resolve model.lang label) actor detail)
    ~val_fg:(Theme.status_color theme tone) ~val_attrs:Attr.bold ()

let draw_tabs pen (row : Rect.t) =
  let { Work_dive_card.grid; theme; model } = pen in
  let tab which ~ko ~en =
    let label = Work_dive_card.say pen ~ko ~en in
    if Work_store.equal_verification_dive_tab model.work.verification_dive_tab which
    then "[" ^ label ^ "]"
    else " " ^ label ^ " "
  in
  if not (Rect.is_empty row) then
    ignore
      (Ops_common.put_line ~clip:row grid ~x:row.x ~y:row.y ~max_w:row.w
         ~style:(Typography.accent ~bg:(Work_dive_card.background pen) ~bold:true theme)
         (Printf.sprintf "[v] %s  %s  %s"
            (tab Verif_tab_evidence ~ko:"증거" ~en:"Evidence")
            (tab Verif_tab_summary ~ko:"요약" ~en:"Summary")
            (tab Verif_tab_rocq ~ko:"Rocq" ~en:"Rocq")))

let draw_line pen (row : Rect.t) (line : Detail_text.styled_line) =
  let { Work_dive_card.grid; theme; _ } = pen in
  let bg = Work_dive_card.background pen in
  let put style =
    ignore
      (Ops_common.put_line ~clip:row grid ~x:row.x ~y:row.y ~max_w:row.w ~style
         line.text)
  in
  match line.tone with
  | Line_section -> Work_dive_card.draw_heading pen row line.text
  | Line_warn -> put (Typography.status ~bg ~bold:true theme Theme.Status_attention)
  | Line_error -> put (Typography.status ~bg theme Theme.Status_critical)
  | Line_ok -> put (Typography.status ~bg theme Theme.Status_ok)
  | Line_accent -> put (Typography.accent ~bg ~bold:true theme)
  | Line_plain | Line_selected -> put (Typography.primary ~bg theme)

let draw_lines pen (rect : Rect.t) ~scroll lines =
  let first =
    Int.min (Detail_text.rows_max_scroll rect (List.length lines)) (Int.max 0 scroll)
  in
  List.iteri
    (fun i line -> draw_line pen { rect with y = rect.y + i; h = 1 } line)
    (List.take rect.h (List.drop first lines))

let draw_body pen (layout : Verification_dive_layout.t) request =
  let model = pen.Work_dive_card.model in
  let scroll = model.nav.inspector_scroll_offset in
  let shown = Verification_dive_layout.lines_rect layout in
  let lines =
    Work_detail_lines.verification_dive_tab_lines ~width:shown.w model request
  in
  draw_lines pen shown ~scroll lines;
  match layout.body with
  | Lines _ -> ()
  | Evidence_over_rejection (evidence, rejection) ->
      let heading (part : Verification_dive_layout.part) ~ko ~en ~total =
        Work_dive_card.draw_heading pen part.heading
          (Work_dive_card.say pen ~ko ~en
          ^ Work_dive_card.position ~shown:part.rows ~total ~scroll ())
      in
      heading evidence ~ko:"검증 증거 번들" ~en:"Verification Evidence Bundle"
        ~total:(List.length lines);
      heading rejection ~ko:"구조화 반려 Diff" ~en:"Structured Rejection Diff"
        ~total:(Work_dive_content.rejection_diff_row_count ~lang:model.lang request);
      Work_dive_card.draw_rejection pen rejection.rows ~scroll request

let verdict_keys pen request =
  match
    Work_decisions.check_verification_verdict_precondition pen.Work_dive_card.model
      request
  with
  | Ok _ ->
      [
        ("a", Work_dive_card.say pen ~ko:"승인" ~en:"Approve");
        ("x", Work_dive_card.say pen ~ko:"반려" ~en:"Reject");
      ]
  | Error _ -> []

let draw_request pen inner (request : Wire_verification.verification_request) =
  let { Work_dive_card.grid; theme; model } = pen in
  let say = Work_dive_card.say pen in
  let layout =
    Verification_dive_layout.of_request ~bp:(Ops_common.layout_bp model) inner
      model.work request
  in
  Work_dive_card.draw_notices pen layout.notices;
  Work_dive_card.draw_title pen layout.title ~title:request.task_title
    ~right_meta:
      (match request.created_at_unix with
      | Some at ->
          Ops_common.format_age ~now_unix:model.freshness.last_wall_unix at
            ~lang:model.lang
      | None -> request.request_id)
    ~subtitle:(Printf.sprintf "%s · @%s" request.task_id request.submitted_by)
    ();
  Ops_common.draw_kv_row grid ~rect:layout.task ~y:layout.task.y ~theme
    ~bg:(Work_dive_card.background pen) ~label_w:task_label_width
    ~key:(say ~ko:"작업" ~en:"Task")
    ~value:
      (Printf.sprintf "%s · %s · @%s" request.task_id request.task_title
         request.submitted_by)
    ~val_fg:theme.accent ();
  Option.iter (draw_verdict pen layout.verdict) request.review_observation;
  draw_tabs pen layout.tabs;
  draw_body pen layout request;
  Work_dive_card.draw_keys pen layout.keys
    ((("v", say ~ko:"증거탭" ~en:"Tab") :: verdict_keys pen request)
    @ [ ("Space", "JSON"); ("Esc", say ~ko:"돌아가기" ~en:"Back") ])

let draw_verification pen ~cache ~rect req_id =
  let { Work_dive_card.grid; theme; model } = pen in
  let say = Work_dive_card.say pen in
  let bp = Ops_common.layout_bp model in
  let title = Work_dive_card.title_of pen ~ko:"검증" ~en:"Verification" req_id in
  let tab_or_back = say ~ko:"[v] 탭 · [Esc] 뒤로" ~en:"[v] Tab · [Esc] Back" in
  match Work_dive_panes.subject model with
  | Some (Verification request) ->
      let card, json = Work_dive_panes.cards ~bp rect model in
      if not (Rect.is_empty card) then
        draw_request pen
          (Work_dive_card.draw_card pen ~cache ~rect:card ~title
             ~subtitle:request.task_title
             ?badge:
               (Option.map
                  (fun (seen : Wire_verification.review_observation) ->
                    Work_dive_card.badge pen (Ops_common.review_state_badge seen.state))
                  request.review_observation)
             ~hotkey:
               (match verdict_keys pen request with
               | [] -> tab_or_back
               | keys -> Work_dive_card.key_hints keys)
             ())
          request;
      if not (Rect.is_empty json) then
        Work_json_card.draw grid ~rect:json ~theme ~model ~cache (Verification request)
  | Some (Goal _ | Task _) | None ->
      let inner =
        Work_dive_card.draw_card pen ~cache ~rect ~title ~hotkey:tab_or_back ()
      in
      let notices, rest = Verification_dive_layout.notices_and_rest inner model.work in
      Work_dive_card.draw_notices pen (Detail_text.ops_pad_content ~bp notices);
      Ops_common.draw_observed_empty grid ~rect:rest ~theme ~lang:model.lang
        model.work.verifications
        ~empty_msg:
          (Say.make
             ~ko:("검증 요청을 찾을 수 없음: " ^ req_id)
             ~en:("Verification not found: " ^ req_id))

let render ~req_id ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  if not (Rect.is_empty rect) then
    let theme = Ops_common.theme_of_model model in
    match
      Rbac_policy.decide_inspector model.auth_session (Nav.Verification_inspector req_id)
    with
    | Rbac.Denied reason ->
        Masc_tui_screens_core.Render_util.draw_locked_panel grid ~cache ~rect ~theme
          ~model
          ~title:(Say.make ~ko:("검증: " ^ req_id) ~en:("Verification: " ^ req_id))
          ~reason
    | Rbac.Allowed -> draw_verification { grid; theme; model } ~cache ~rect req_id

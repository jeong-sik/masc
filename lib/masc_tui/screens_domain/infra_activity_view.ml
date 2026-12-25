open Masc_tui_core
open Masc_tui_ui
open Masc_tui_store
module H = Domain_helpers

let draw_entries ~(model : Model.t) ~cache ~grid ~rect ~theme ~bp ~selected entries =
  let lang = model.lang and infra = model.infra in
  let focused = Pane_focus.pane_focused model 0 in
  let inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ~focused
         ~hotkey:
           (Say.resolve lang
              (Say.make ~ko:"[s] 소스 · [Space] 레벨 · [/] 필터"
                 ~en:"[s] Source · [Space] Level · [/] Filter"))
         (Say.resolve lang
            (Say.make ~ko:"실시간 활동 · 시스템 로그" ~en:"Activity & System Logs")))
  in
  if not (Rect.is_empty inner) then
    if Array.length entries > 0 then
      Activity_entry_table.draw ~model ~grid ~rect:inner ~theme ~bp ~focused
        ~selected entries
    else
      H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp inner) ~theme
        (Say.resolve lang
           (if infra.logs_loaded || infra.activity_events <> [] then
              Say.make ~ko:"필터에 일치하는 항목이 없습니다"
                ~en:"No entries match active filters"
            else
              Say.make ~ko:"로그·이벤트 스트림 연결 대기 중…"
                ~en:"Waiting for log & event streams…"))

let draw_acting ~(model : Model.t) ~cache ~grid ~rect ~theme ~bp keepers =
  let lang = model.lang in
  let focused = Pane_focus.pane_focused model 2 in
  let inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ~focused
         ~hotkey:
           (Say.resolve lang
              (Say.make ~ko:"[Enter] 트레이스 · [a] 닫기"
                 ~en:"[Enter] Trace · [a] Hide"))
         (Say.resolve lang (Say.make ~ko:"활동 중 Keeper" ~en:"Acting Keepers")))
  in
  if Rect.is_empty inner then ()
  else if keepers = [] then
    H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp inner) ~theme
      (Say.resolve lang
         (Say.make ~ko:"현재 활동 중인 Keeper 없음" ~en:"No actively acting keepers"))
  else
    H.draw_selectable_rows ~grid ~rect:inner ~theme ~focused ~scroll:0
      ~selected:model.infra.acting_selected_index keepers
      ~draw:(fun ~(line : Rect.t) ~bg ~selected keeper ->
        ignore
          (H.put_clipped ~grid ~clip:line ~x:(line.x + 2) ~y:line.y
             ~max_w:(Int.max 0 (line.w - 3))
             ~style:(H.row_text_style ~theme ~selected ~focused ~bg)
             (Printf.sprintf "%s @%s" (Glyph.to_utf8 Glyph.Live_working) keeper)))

let render_activity_logs ~(model : Model.t) ~cache ~rect ~theme ~bp grid =
  let infra = model.infra in
  let logs = Infra_store.visible_logs infra in
  let events = Infra_store.visible_activity_events infra in
  let entries =
    Array.of_list (Infra_store.timeline_of_source infra.source_filter ~logs ~events)
  in
  let selected = Text_util.clamp_index (Array.length entries) infra.selected_index in
  let acting = Infra_lists.acting_keepers model in
  let panes = Activity_log_layout.panes ~bp rect model in
  Activity_filter_bar.draw ~model ~grid ~rect:panes.filters ~theme
    ~logs:(List.length logs) ~events:(List.length events)
    ~acting:(List.length acting);
  draw_entries ~model ~cache ~grid ~rect:panes.entries ~theme ~bp ~selected entries;
  Activity_entry_detail.draw ~model ~cache ~grid ~rect:panes.detail ~theme ~bp
    (if Array.length entries = 0 then None else Some entries.(selected));
  Option.iter
    (fun rect -> draw_acting ~model ~cache ~grid ~rect ~theme ~bp acting)
    panes.acting

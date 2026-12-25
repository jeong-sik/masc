open Masc_tui_core
open Masc_tui_ui
open Masc_tui_store

let split_dive_with_json ~(model : Model.t) (rect : Rect.t) =
  let bp = Ops_common.layout_bp model in
  if model.infra.show_raw_json && rect.w >= 88 then
    let ratio =
      Sidebar_layout.effective_split_ratio_for_width ~total_w:rect.w ~base:0.58 model
    in
    match Layout.split_h_bp bp rect [ Layout.Ratio ratio; Layout.Flex 1 ] with
    | [ l; r ] -> (l, r)
    | _ -> (rect, Rect.empty)
  else if model.infra.show_raw_json then (Rect.empty, rect)
  else (rect, Rect.empty)

let render_opt_in_json_tree grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~cache json =
  let spec : Card.spec =
    {
      (Card.default_spec
         ~title:
           (Ops_common.say model ~ko:"구조화 JSON 트리 [Space]"
              ~en:"Structured Json_tree [Space]"))
      with
      footer_hint =
        Some
          (if rect.w >= 44 then
             Ops_common.say model ~ko:"[↑↓] 스크롤 · [Tab] 본문 · [Space] 숨김"
               ~en:"[↑↓] Scroll · [Tab] Main · [Space] Hide"
           else "[↑↓] · [Tab] · [Space]");
      elevated = false;
      focused =
        (match Pane_layout.dive_work_json_pane_index model with
        | Some idx -> Pane_focus.pane_focused model idx
        | None -> false);
    }
  in
  let inner = Card.draw ~cache grid ~rect ~theme spec in
  if not (Rect.is_empty inner) then begin
    let pad_x = Ops_common.pad_x_for ~model inner in
    let content = Card.pad_inner ~pad_x inner in
    let scrubbed = Ops_common.scrub_json_secrets json in
    let lines = Json_tree.flatten ~max_depth:4 ~redact_secrets:true scrubbed in
    ignore
      (Json_tree.draw grid ~rect:content ~theme
         ~scroll:model.nav.json_scroll_offset lines)
  end

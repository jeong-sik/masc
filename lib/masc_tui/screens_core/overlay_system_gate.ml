open Masc_tui_core
open Masc_tui_term
open Masc_tui_store

let draw_micro_viewport (card : Gate_card.t) ~window (m : Model.t) =
  let cols = Cell_grid.cols card.grid and rows = Cell_grid.rows card.grid in
  let warning = Glyph.to_utf8 Glyph.Warning_triangle in
  let action = Glyph.to_utf8 Glyph.Action_required in
  let waiting = Attention.count m.attention in
  let drafts =
    (if Drafts.has_non_empty_draft m.drafts then 1 else 0)
    + Drafts.other_keepers_draft_count m.drafts
  in
  let inner =
    Gate_card.frame card ~window
      (Say.make ~ko:"마이크로 뷰포트 가드" ~en:"Micro Viewport Guard")
  in
  Gate_card.lines card inner ~rail:Theme.Status_attention
    [
      ( Gate_card.Status Theme.Status_attention
      , Say.make
          ~ko:(Printf.sprintf "%s 화면 크기 %dx%d (< 80x24)" warning cols rows)
          ~en:(Printf.sprintf "%s Viewport %dx%d (< 80x24)" warning cols rows) );
      ( Gate_card.Body
      , Say.make
          ~ko:(Printf.sprintf "%s 조치 대기열: %d건" action waiting)
          ~en:(Printf.sprintf "%s Action Queue: %d" action waiting) );
      ( Gate_card.Quiet
      , Say.make
          ~ko:(Printf.sprintf "보호된 초안: %d건 · 화면 80x24 이상 필요" drafts)
          ~en:(Printf.sprintf "Protected drafts: %d · Resize >= 80x24" drafts) );
    ]

let render_system_gate grid ~cache ~rect:outer ~theme ~(model : Model.t) ~gate =
  let card = { Gate_card.grid; cache; theme; lang = model.lang } in
  let window = System_gate_layout.window ~outer in
  match gate, model.image_inspector with
  | Nav.Media_viewer, Some inspector -> Overlay_image_inspector.draw card ~outer inspector
  | Nav.Media_viewer, None -> Overlay_media_viewer.draw card ~outer model
  | Nav.Server_offline, (Some _ | None) -> Overlay_server_offline.draw card ~window model
  | Nav.Auth_gate, (Some _ | None) -> Overlay_auth_gate.draw card ~window model
  | Nav.Micro_viewport, (Some _ | None) -> draw_micro_viewport card ~window model

open Masc_tui_core
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let frame card ~window ~view artifact =
  let format =
    Option.fold ~none:`Markdown ~some:Wire_artifacts.artifact_format_of_entry artifact
  in
  let name = match format with `Html -> "HTML" | `Markdown -> "MD" in
  let extension = Wire_artifacts.artifact_extension format in
  let view =
    match view with
    | `Document -> Say.make ~ko:"문서" ~en:"Doc"
    | `Raw_source -> Say.make ~ko:"원본" ~en:"Raw"
  in
  Gate_card.frame card ~window
    ~badge:
      (Gate_card.badge card ~tone:Theme.Status_active
         (Say.map (fun view -> name ^ " · " ^ view) view))
    ~hotkey:
      (Say.make
         ~ko:
           (Printf.sprintf "[v] 문서/원본 · [y] %s 복사 · [e] %s 저장 · [Esc]" name
              extension)
         ~en:
           (Printf.sprintf "[v] Doc/Raw · [y] Copy %s · [e] Export %s · [Esc]" name
              extension))
    ~footer_hint:
      (Say.make ~ko:"[r] 재조회 · [o] 열기 · [H] SHA" ~en:"[r] Retry · [o] Open · [H] SHA")
    (Say.make ~ko:"미디어 · 산출물 뷰어" ~en:"Media & Artifact Viewer")

let sha_width = 14

let facts (artifact : Wire_artifacts.artifact_entry) =
  Printf.sprintf "ID: %s · r%d · %s · %s · SHA: %s" artifact.id artifact.revision
    artifact.body.mime
    (Format_val.format_value Format_val.Bytes (float_of_int artifact.body.bytes))
    (Masc_tui_term.Grapheme.truncate_to_width ~max_width:sha_width artifact.body.sha256)

let draw_header (card : Gate_card.t) ~(header : Rect.t) ~place
    (artifact : Wire_artifacts.artifact_entry) =
  let line offset tone text =
    if offset < header.h then
      Gate_card.line card
        ~rect:(Rect.make ~x:header.x ~y:(header.y + offset) ~w:header.w ~h:1)
        tone (Say.literal text)
  in
  line 0 Gate_card.Strong artifact.title;
  line 1 Gate_card.Muted (facts artifact ^ place);
  Card.draw_hairline ~pad_x:0 ~bg:(Gate_card.bg card) card.grid ~rect:header
    ~y:(header.y + 2) ~theme:card.theme

let draw_artifact (card : Gate_card.t) (viewer : System_gate_layout.viewer) (m : Model.t)
    artifact =
  let rows = System_gate_layout.viewer_rows ~theme:card.theme viewer m artifact in
  let total = List.length rows in
  let max_scroll = Int.max 0 (total - viewer.body.h) in
  let scroll = Store_scroll.clamp_scroll ~max_scroll m.knowledge.detail_scroll_offset in
  let place =
    if max_scroll > 0 && viewer.body.h > 0 then
      Printf.sprintf " · [%d/%d]" (scroll + 1) total
    else ""
  in
  draw_header card ~header:viewer.header ~place artifact;
  match rows with
  | _ :: _ ->
      Artifact_body_view.draw card.grid ~rect:viewer.body ~theme:card.theme ~scroll rows
  | [] -> (
      match
        Knowledge_documents_store.artifact_detail_failure_for_entry artifact m.knowledge
      with
      | Some reason ->
          Gate_card.line card ~rect:viewer.body Gate_card.Keys
            (Say.make
               ~ko:(Printf.sprintf "본문 조회 실패: %s · [r] 재시도" reason)
               ~en:(Printf.sprintf "Body fetch failed: %s · [r] retry" reason))
      | None ->
          Gate_card.line card ~rect:viewer.body Gate_card.Quiet
            (Say.make ~ko:"본문 불러오는 중 또는 미리보기 없음"
               ~en:"Loading body or no inline preview"))

let draw card ~outer (m : Model.t) =
  let viewer = System_gate_layout.viewer ~outer in
  let artifact = Pane_focus.focused_artifact m in
  let inner =
    frame card ~window:viewer.window ~view:m.knowledge.artifact_view_mode artifact
  in
  match artifact with
  | Some artifact -> draw_artifact card viewer m artifact
  | None ->
      Gate_card.lines card inner ~rail:Theme.Status_active
        [
          ( Gate_card.Quiet
          , Say.make ~ko:"선택된 미디어 또는 산출물이 없습니다."
              ~en:"No media or artifact selected." );
          (Gate_card.Body, Say.make ~ko:"[Esc] 돌아가기" ~en:"[Esc] Return");
        ]

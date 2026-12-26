open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let title (st : Model.image_inspector_state) =
  let number = st.index + 1 and total = Int.max 1 (List.length st.images) in
  Say.make
    ~ko:(Printf.sprintf "이미지 인스펙터 (%d/%d)" number total)
    ~en:(Printf.sprintf "Image Inspector (%d/%d)" number total)

(* The size the message gave, or else the one the read picture has. *)
let dimensions (st : Model.image_inspector_state) (image : Wire_chat_history.retained_image)
    =
  match image.width, image.height with
  | Some w, Some h when w > 0 && h > 0 -> Some (w, h)
  | Some _, (Some _ | None) | None, (Some _ | None) ->
      Option.bind (Observed.to_option st.fetched)
        (fun (picture : Model.inspector_fetched_image) -> picture.dims)

let facts st (image : Wire_chat_history.retained_image) =
  let name =
    match image.filename, image.attachment_id with
    | Some name, _ | None, Some name -> name
    | None, None -> image.media_path
  in
  let size =
    match image.bytes with
    | Some bytes when bytes > 0 ->
        Some (Format_val.format_value Format_val.Bytes (float_of_int bytes))
    | Some _ | None -> None
  in
  let dimensions =
    Option.map (fun (w, h) -> Printf.sprintf "%dx%d" w h) (dimensions st image)
  in
  List.filter_map Fun.id [ Some name; image.mime_type; dimensions; size ]
  |> List.filter (fun fact -> not (String.equal fact ""))
  |> String.concat " · "

let draw_header (card : Gate_card.t) ~(content : Rect.t) st =
  let facts =
    match Image_inspector_model.current_inspected_image st with
    | None -> Say.make ~ko:"선택된 이미지 없음" ~en:"No image selected"
    | Some image -> Say.literal (facts st image)
  in
  Gate_card.line card ~rect:content Gate_card.Strong facts;
  Card.draw_hairline ~bg:(Gate_card.bg card) ~pad_x:0 card.grid ~rect:content
    ~y:(content.y + 1) ~theme:card.theme

let draw_picture (card : Gate_card.t) ~(canvas : Rect.t) (st : Model.image_inspector_state)
    (picture : Model.inspector_fetched_image) =
  match picture.decoded_rgba with
  | Ok image ->
      let window =
        Image_inspector_model.inspector_viewport_window
          ~img_px:(image.width, image.height) ~zoom:st.zoom ~pan_x:st.pan_x
          ~pan_y:st.pan_y ~cols:canvas.w ~rows:canvas.h
      in
      Halfblock.draw_rgba card.grid ~rect:canvas ~bg_rgb:card.theme.surface_2
        ~viewport:
          {
            Halfblock.src_x = window.x;
            src_y = window.y;
            src_w = window.width;
            src_h = window.height;
          }
        image
  | Error reason ->
      let size =
        match picture.dims with
        | Some (w, h) -> Printf.sprintf " (%dx%d)" w h
        | None -> ""
      in
      Gate_card.line card ~rect:canvas Gate_card.Quiet
        (Say.make
           ~ko:(Printf.sprintf "이미지를 그릴 수 없습니다%s (%s) · [o] 밖에서 열기" size reason)
           ~en:
             (Printf.sprintf "Image preview unavailable%s (%s) · [o] Open externally" size
                reason))

let draw_canvas card ~canvas (st : Model.image_inspector_state) =
  match st.fetched with
  | Observed.Value { data; _ } -> draw_picture card ~canvas st data
  | Observed.Loading _ ->
      Gate_card.line card ~rect:canvas Gate_card.Quiet
        (Say.make ~ko:"◌ 이미지 불러오는 중…" ~en:"◌ Loading image…")
  | Observed.Failed { reason; _ } ->
      Gate_card.line card ~rect:canvas (Gate_card.Status Theme.Status_critical)
        (Say.make
           ~ko:("이미지 로드 실패: " ^ reason ^ " · [r] 재시도")
           ~en:("Failed to load image: " ^ reason ^ " · [r] Retry"))
  | Observed.Absent | Observed.Unreported ->
      Gate_card.line card ~rect:canvas Gate_card.Quiet
        (Say.make ~ko:"[r] 이미지 불러오기" ~en:"[r] Load image")

let draw card ~outer (st : Model.image_inspector_state) =
  let window = Image_inspector_model.inspector_modal_rect ~outer in
  let zoom = Printf.sprintf "%.0f%%" (Float.round (st.zoom *. 100.0)) in
  let inner =
    Gate_card.frame card ~window
      ~badge:(Gate_card.badge card ~tone:Theme.Status_active (Say.literal zoom))
      ~hotkey:
        (Say.make ~ko:"[+/-] 확대 · [hjkl] 이동 · [</>] 전환 · [Esc]"
           ~en:"[+/-] Zoom · [hjkl] Pan · [</>] Prev/Next · [Esc]")
      ~footer_hint:
        (Say.make ~ko:"[0] 원본 · [o] 열기 · [e] 저장 · [y] ID복사 · [r] 재조회"
           ~en:"[0] Reset · [o] Open · [e] Save · [y] Copy ID · [r] Reload")
      (title st)
  in
  let content = System_gate_layout.content inner in
  if not (Rect.is_empty content) then begin
    draw_header card ~content st;
    let canvas = Image_inspector_model.inspector_canvas_rect_of_modal window in
    if not (Rect.is_empty canvas) then draw_canvas card ~canvas st
  end

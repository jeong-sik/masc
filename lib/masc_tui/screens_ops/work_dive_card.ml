open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

type pen = {
  grid : Cell_grid.t;
  theme : Theme.t;
  model : Model.t;
}

let background pen = Color.of_rgb pen.theme.surface_1
let say pen = Ops_common.say pen.model

let focused_pane pen =
  if Pane_focus.body_has_focus pen.model then Pane_layout.focused_dive_pane pen.model
  else None

let badge pen (glyph, tone, label) : Card.badge =
  { glyph = Some glyph; text = Say.resolve pen.model.lang label; tone = Some tone }

let title_of pen ~ko ~en id =
  Printf.sprintf "%s %s %s: %s"
    (Say.resolve pen.model.lang (Nav.workspace_label Nav.Work))
    (Glyph.to_utf8 Glyph.Prompt_caret)
    (say pen ~ko ~en) id

let draw_card pen ~cache ~rect ~title ?subtitle ?badge ~hotkey () =
  Card.draw ~cache pen.grid ~rect ~theme:pen.theme
    {
      (Card.default_spec ~title) with
      subtitle;
      badge;
      hotkey = Some hotkey;
      focused =
        Pane_focus.body_has_focus pen.model
        && not (Work_json_card.has_focus pen.model);
    }

let draw_title pen (rect : Rect.t) ~title ~right_meta ?subtitle () =
  if not (Rect.is_empty rect) then
    Card.draw_section_band
      ~pad_x:(Ops_common.pad_x_for ~model:pen.model rect)
      pen.grid ~rect ~theme:pen.theme ~left_title:title ~right_meta ?subtitle ()

let draw_heading pen (rect : Rect.t) ?focused label =
  if not (Rect.is_empty rect) then
    Card.draw_hairline ~pad_x:0 ~bg:(background pen) ?focused ~label pen.grid ~rect
      ~y:rect.y ~theme:pen.theme

let no_listed_tasks pen (goal : Wire_goals.goal option) =
  match
    Option.bind goal (fun (goal : Wire_goals.goal) ->
        Work_store.goal_task_counts ~goal_id:goal.id pen.model.work)
  with
  | Some (Ok { Wire_tasks.total; _ }) when total > 0 ->
      Say.make
        ~ko:(Printf.sprintf "연결된 작업 %d개가 이 목록에 없습니다" total)
        ~en:(Printf.sprintf "Linked tasks not in this list: %d" total)
  | Some (Ok _ | Error _) | None ->
      Say.make ~ko:"표시할 연결 작업이 없습니다" ~en:"No linked tasks in this read"

let draw_notices pen rect =
  ignore
    (Ops_common.draw_verification_read_notices pen.grid ~rect ~theme:pen.theme
       ~lang:pen.model.lang pen.model.work)

let position ?(unit = "") ~(shown : Rect.t) ~total ~scroll () =
  if shown.h <= 0 || total <= shown.h then ""
  else
    let first = Int.min (total - shown.h) (Int.max 0 scroll) in
    let last = first + shown.h in
    Printf.sprintf " · L%d-%d/%d%s" (first + 1) last total
      (if last < total then Printf.sprintf " · ↓ +%d%s" (total - last) unit else "")

let draw_rejection pen rect ~scroll request =
  if not (Rect.is_empty rect) then
    ignore
      (Diff.draw pen.grid ~rect ~theme:pen.theme ~scroll
         (Work_verification_parts.build_rejection_diff_rows ~model:pen.model request))

type row = {
  status : Glyph.t * Theme.status_token * Say.t;
  text : string;
  who : string option;
}

(* The rail of the selected row has the first cell, and the second is free. *)
let row_indent = 2

(* Who has it is left out where the text would keep fewer cells than this. *)
let text_min_width = 4

let draw_row pen ~(rect : Rect.t) ~lit ~selected { status = glyph, tone, label; text; who } =
  let theme = pen.theme in
  let bg =
    if selected && lit then Color.of_rgb theme.selection_bg
    else if selected then Color.of_rgb theme.surface_2
    else background pen
  in
  if selected then begin
    Cell_grid.fill_rect ~clip:rect pen.grid ~rect ~style:(Typography.primary ~bg theme) ();
    if lit then
      Card.draw_left_rail ~bg ~tone:Theme.Status_active pen.grid ~x:rect.x ~y:rect.y
        ~h:1 ~theme
    else
      Card.draw_left_rail ~bg ~color:theme.border_inactive pen.grid ~x:rect.x
        ~y:rect.y ~h:1 ~theme
  end;
  let put ~x ~max_w ~style text =
    Ops_common.put_line ~clip:rect pen.grid ~x ~y:rect.y ~max_w ~style text
  in
  let x = rect.x + row_indent and room = Int.max 0 (rect.w - row_indent) in
  let badge_w =
    put ~x ~max_w:room
      ~style:(Typography.status ~bg ~bold:true theme tone)
      (Printf.sprintf "%s %s  " (Glyph.to_utf8 glyph) (Say.resolve pen.model.lang label))
  in
  let who = Option.fold who ~none:"" ~some:(fun name -> " @" ^ name) in
  let who_w = Grapheme.display_width who in
  let who_room = if who_w > 0 then who_w + 1 else 0 in
  ignore
    (put ~x:(x + badge_w)
       ~max_w:(Int.max 0 (room - badge_w - who_room))
       ~style:
         (if selected && lit then Typography.anchor ~bg theme
          else Typography.primary ~bg theme)
       text);
  if who_w > 0 && room > badge_w + who_w + text_min_width then
    ignore
      (put ~x:(Rect.right rect - who_w) ~max_w:who_w ~style:(Typography.whisper ~bg theme) who)

let draw_rows pen (rect : Rect.t) ~focused ~scroll ~selected rows =
  let first, _ =
    Table.compute_viewport ~total_rows:(List.length rows) ~viewport_rows:rect.h ~scroll
      ~selected:(Some selected)
  in
  List.iteri
    (fun i row ->
      draw_row pen
        ~rect:{ rect with y = rect.y + i; h = 1 }
        ~lit:focused
        ~selected:(Int.equal (first + i) selected)
        row)
    (List.take rect.h (List.drop first rows))

let key_hints keys =
  String.concat " · "
    (List.map (fun (key, label) -> Printf.sprintf "[%s] %s" key label) keys)

let draw_keys pen rect keys =
  ignore
    (Ops_common.draw_keycap_bar pen.grid ~rect ~theme:pen.theme ~bg:(background pen) keys)

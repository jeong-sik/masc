open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

let has_keys model pane =
  Pane_focus.body_has_focus model
  && Model.equal_pulse_pane (Model.active_pulse_pane model) pane

let put grid ~(clip : Rect.t) ~x ~w ~style text =
  let text = Grapheme.truncate_to_width ~max_width:(Int.max 0 w) text in
  ignore (Cell_grid.put_text ~clip grid ~x ~y:clip.y ~style text)

type notice = Quiet of string | Broken of string

let marked (model : Model.t) glyph ~ko ~en =
  let mark = Glyph.to_utf8 glyph ^ " " in
  Say.resolve model.lang (Say.make ~ko:(mark ^ ko) ~en:(mark ^ en))

let put_notice grid ~(area : Rect.t) ~theme notice =
  let style, text =
    match notice with
    | Quiet text -> (Typography.whisper theme, text)
    | Broken text -> (Typography.status ~bold:true theme Theme.Status_critical, text)
  in
  put grid ~clip:area ~x:area.x ~w:area.w ~style text

type row = { clip : Rect.t; bg : Color.t; focused : bool }

let row grid ~(inner : Rect.t) ~(theme : Theme.t) ~y ~chosen ~has_keys =
  let clip = Rect.make ~x:inner.x ~y ~w:inner.w ~h:1 in
  if not chosen then { clip; bg = Color.of_rgb theme.surface_1; focused = false }
  else
    let bg = Color.of_rgb (if has_keys then theme.selection_bg else theme.surface_2) in
    let rail =
      if has_keys then Typography.accent ~bg ~bold:true theme
      else Style.make ~fg:(Color.of_rgb theme.border_inactive) ~bg ()
    in
    Cell_grid.fill_rect ~clip:inner grid ~rect:clip
      ~style:(Typography.primary ~bg theme) ();
    Cell_grid.put_glyph ~clip grid ~x:inner.x ~y ~style:rail Glyph.Left_rail;
    { clip; bg; focused = has_keys }

let first_shown ~total ~room ~chosen =
  Int.max 0 (Int.min (total - room) (chosen - room + 1))

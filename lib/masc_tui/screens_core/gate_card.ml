open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

type t = {
  grid : Cell_grid.t;
  cache : Card.Cache.t;
  theme : Theme.t;
  lang : Say.lang;
}

type tone =
  | Strong
  | Body
  | Muted
  | Quiet
  | Keys
  | Status of Theme.status_token

let bg { theme; _ } = Color.of_rgb theme.surface_2

let style card tone =
  let bg = bg card and theme = card.theme in
  match tone with
  | Strong -> Typography.anchor ~bg theme
  | Body -> Typography.primary ~bg theme
  | Muted -> Typography.structure ~bg theme
  | Quiet -> Typography.whisper ~bg theme
  | Keys -> Typography.accent ~bg ~bold:true theme
  | Status token -> Typography.status ~bg ~bold:true theme token

let badge { lang; _ } ?glyph ~tone text =
  { Card.glyph; text = Say.resolve lang text; tone = Some tone }

let frame { grid; cache; theme; lang } ~window ?badge ?hotkey ?footer_hint title =
  Card.draw ~cache grid ~rect:window ~theme
    {
      (Card.default_spec ~title:(Say.resolve lang title)) with
      badge;
      hotkey = Option.map (Say.resolve lang) hotkey;
      footer_hint = Option.map (Say.resolve lang) footer_hint;
      focused = true;
      elevated = true;
    }

let line card ~(rect : Rect.t) tone text =
  if not (Rect.is_empty rect) then
    ignore
      (Cell_grid.put_text ~clip:rect card.grid ~x:rect.x ~y:rect.y
         ~style:(style card tone)
         (Grapheme.truncate_to_width ~max_width:rect.w (Say.resolve card.lang text))
        : int)

let blank = (Quiet, Say.literal "")
let rail_rows = 2
let rail_w = 2

let lines card (inner : Rect.t) ~rail rows =
  let content = System_gate_layout.content ~pad_y:(if inner.h >= 7 then 1 else 0) inner in
  if not (Rect.is_empty content) then begin
    Card.draw_left_rail ~bg:(bg card) ~tone:rail card.grid ~x:content.x ~y:content.y
      ~h:(Int.min rail_rows content.h) ~theme:card.theme;
    List.take content.h rows
    |> List.iteri (fun offset (tone, text) ->
           let rect =
             Rect.make ~x:(content.x + rail_w) ~y:(content.y + offset)
               ~w:(Int.max 0 (content.w - rail_w)) ~h:1
           in
           line card ~rect tone text)
  end

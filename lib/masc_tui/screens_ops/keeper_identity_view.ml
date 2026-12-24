open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

let render_identity_tab grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~name =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let pad_x = Ops_common.pad_x_for ~model rect in
    let content = Card.pad_inner ~pad_x rect in
    if not (Rect.is_empty content) then begin
      let ks = Keeper_context_store.get_keeper ~keeper:name model.keeper_context in
      let lines =
        Keeper_identity_rows.keeper_identity_lines ~width:content.w ~name model
      in
      let max_skip = Int.max 0 (List.length lines - content.h) in
      let skip = Int.min max_skip (Int.max 0 ks.identity_scroll_offset) in
      let y = ref content.y and bot = Rect.bottom content in
      List.iter
        (fun (ln : Detail_text.styled_line) ->
          if !y < bot then begin
            (match ln.tone with
            | Detail_text.Line_selected ->
                let row_rect = Rect.make ~x:content.x ~y:!y ~w:content.w ~h:1 in
                let row_bg = Color.of_rgb theme.selection_bg in
                Cell_grid.fill_rect ~clip:content grid ~rect:row_rect
                  ~style:
                    (Style.make ~fg:(Color.of_rgb theme.text_primary) ~bg:row_bg
                       ())
                  ();
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w
                     ~style:(Typography.anchor ~bg:row_bg theme)
                     ln.text)
            | Detail_text.Line_section ->
                Card.draw_hairline ~pad_x:0 ~bg ~label:ln.text grid ~rect:content
                  ~y:!y ~theme
            | Detail_text.Line_accent ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w
                     ~style:
                       (Typography.status ~bg ~bold:true theme
                          Theme.Status_active)
                     ln.text)
            | Detail_text.Line_error ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w
                     ~style:(Typography.status ~bg theme Theme.Status_critical)
                     ln.text)
            | Detail_text.Line_warn ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w
                     ~style:(Typography.status ~bg theme Theme.Status_attention)
                     ln.text)
            | Detail_text.Line_ok ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w
                     ~style:
                       (Typography.status ~bg ~bold:true theme Theme.Status_ok)
                     ln.text)
            | Detail_text.Line_plain ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w ~style:(Typography.structure ~bg theme)
                     ln.text));
            incr y
          end)
        (Store_scroll.drop skip lines)
    end

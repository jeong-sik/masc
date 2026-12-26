open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

type standing = Usual | Found | Current

let standing index (search : Artifact_body.search option) =
  match search with
  | Some { row = Some row; _ } when Int.equal row index -> Current
  | Some { found; _ } when List.mem index found -> Found
  | Some _ | None -> Usual

let styled (theme : Theme.t) standing (style : Style.t) =
  match standing with
  | Usual -> style
  | Found ->
      Style.with_bg (Color.of_rgb theme.selection_bg) style |> Style.add_attr Attr.bold
  | Current ->
      Style.make ~fg:(Color.of_rgb theme.surface_0) ~bg:(Color.of_rgb theme.accent)
        ~attrs:Attr.bold ()

let background (theme : Theme.t) = Color.of_rgb theme.surface_1

let fill grid ~rect ~theme standing =
  Cell_grid.fill_rect ~clip:rect grid ~rect
    ~style:(styled theme standing (Typography.primary ~bg:(background theme) theme))
    ()

let draw_row grid ~(rect : Rect.t) ~(theme : Theme.t) standing row =
  let bg = background theme in
  let styled = styled theme standing in
  match row with
  | Artifact_body.Html line ->
      Html_doc.draw_line grid ~rect ~style_override:(styled line.style) line
  | Artifact_body.Markdown line ->
      fill grid ~rect ~theme standing;
      let restyled (span : Markdown.styled_span) = { span with style = styled span.style } in
      Markdown.draw_line grid ~rect { line with spans = List.map restyled line.spans }
  | Artifact_body.Plain { gutter; text; continues = _ } ->
      fill grid ~rect ~theme standing;
      let put ~x ~style text =
        Cell_grid.put_text ~clip:rect grid ~x ~y:rect.y ~style text
      in
      let gutter_w = put ~x:rect.x ~style:(styled (Typography.whisper ~bg theme)) gutter in
      ignore
        (put ~x:(rect.x + gutter_w) ~style:(styled (Typography.primary ~bg theme)) text
          : int)

let draw grid ~(rect : Rect.t) ~theme ~scroll ?search rows =
  if not (Rect.is_empty rect) then begin
    fill grid ~rect ~theme Usual;
    List.drop scroll rows |> List.take rect.h
    |> List.iteri (fun offset row ->
           draw_row grid ~theme
             ~rect:(Rect.make ~x:rect.x ~y:(rect.y + offset) ~w:rect.w ~h:1)
             (standing (scroll + offset) search)
             row)
  end

(** Pure Markdown renderer painting directly onto {!Masc_tui_term.Cell_grid.t}
    with explicit {!Masc_tui_core.Theme.t}, v2.5 4-tier typography (bold bright
    headings with hairline, italic blockquotes with [▎] rail, elevated [surface_2]
    inline code, recessed [surface_0] syntax-highlighted fenced code via
    {!Code_lexer}), CJK-safe wrapping, and frame-local OSC 8 clickable links. *)

module Rect = Masc_tui_core.Rect
module Theme = Masc_tui_core.Theme
module Style = Masc_tui_term.Style
module Cell_grid = Masc_tui_term.Cell_grid

type styled_span = Markdown_line.span = {
  text : string;
  style : Style.t;
  hyperlink : string option;
}

type rendered_line = Markdown_line.t = {
  spans : styled_span list;
  image_part : Cell_grid.document_image_part option;
}

type embed_image = Markdown_inline.embed_image = {
  label : string;
  path : string;  (** Server path the retained image is fetched from. *)
  rows : int;  (** Rows the image takes below [label]; [0] shows [label] only. *)
  fallback : string;  (** Shown in those rows until the image is drawn. *)
}

type embed_shown = Markdown_inline.embed_shown =
  | Embed_link of { label : string; uri : string }
      (** Drawn as a link to [uri], so it is picked and followed like one. *)
  | Embed_image of embed_image
      (** A paragraph that holds only this embed shows [label] and then the
          image rows. Inside other text it shows [label] muted. *)
  | Embed_audio of { label : string; attachment : string }
      (** Inline audio attachment marker with play hint. *)
  | Embed_video of { label : string; attachment : string; poster : embed_image option }
      (** Video attachment with optional retained poster image preview. *)
  | Embed_midi of { label : string; attachment : string }
      (** MIDI attachment marker (never treated as plain audio). *)
  | Embed_youtube of { video_id : string; start_s : int option; label : string option }
      (** Clickable YouTube watch link with optional start timestamp. *)
  | Embed_document of {
      label : string;
      attachment : string;
      format_badge : string;
      preview : embed_image option;
    }
      (** Typed document attachment card (PDF, HWP, HWPX, DOC, DOCX, XLS, XLSX,
          PPT, PPTX) with optional retained page PNG preview rendered by
          [Document_graphics]. *)
  | Embed_note of string  (** Shown muted; it goes nowhere. *)

type embed = Markdown_inline.embed = {
  raw : string;
      (** What the server found outside code. An Obsidian embed's [raw] is the
          embed as written, and each place it occurs in a text run is drawn as
          [shown]. A Markdown image's [raw] is only its URL as written, so a
          Markdown image is found by its destination instead. That URL can
          differ from an [Embed_image]'s [path]: an attachment URL is fetched
          from its SHA-256 media path. *)
  shown : embed_shown;
}

val render_lines :
  theme:Theme.t ->
  width:int ->
  ?osc8:bool ->
  ?embeds:embed list ->
  ?base_style:Style.t ->
  string ->
  rendered_line list
(** Parse CommonMark with tables, strike-through and task-list extensions.
    Wrap styled rows to [width] columns (minimum eight). Closed [mermaid]
    fences within the inline renderer limits are rendered
    inline via {!Mermaid.render_adaptive}. The [pele] fence uses the same
    text drawing. Fenced [alphatex] and [atex] are drawn as tablature via
    {!Alphatex.render_tab}. Unsupported input keeps its code and, for scores,
    the parse or layout diagnostic. Inline code that is exactly one CSS
    [#RRGGBB] literal, and every such literal in a [css] fence, is drawn on
    the color it names. When [osc8] is [true] (default),
    links attach their URI to {!styled_span.hyperlink} for OSC 8 interning;
    when [false], links include a muted italic [" (target)"] preview so the
    destination stays visible. *)

val draw_line :
  Cell_grid.t -> rect:Rect.t -> ?osc8:bool -> rendered_line -> unit
(** Paint a prepared line in a one-row rectangle without clearing its background.
    Registers its document image part and, by default, interns its OSC 8 links. *)

val link_first_lines : rendered_line list -> (string * int) list
(** Each distinct link target in [lines], with the index of the first line it
    is on, in reading order. *)

val draw_lines :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  ?osc8:bool ->
  ?scroll:int ->
  rendered_line list ->
  int
(** Draw prepared lines with the same scrolling as {!draw}. Literal text
    can share a scrollable area with Markdown without entering the parser. *)

val draw :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  ?osc8:bool ->
  ?scroll:int ->
  ?selected_link:string ->
  ?embeds:embed list ->
  string ->
  int
(** Render Markdown directly onto [Cell_grid.t], interning OSC 8 hyperlinks in
    the grid's frame-local link table when [osc8] is [true]. Spans linking to
    [selected_link] are drawn in reverse video. Returns total rendered line
    count. *)

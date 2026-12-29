(** One row of a Keeper's transcript: how it is built from text, Markdown and a tool call, and how a list of rows is drawn. *)

type transcript_row
(** One row of the chat transcript. *)

val make_row : ?rail_rgb:Masc_tui_core.Theme.rgb -> ?prefix:string -> prefix_fg:Masc_tui_core.Theme.rgb -> ?prefix_attrs:Masc_tui_term.Attr.t -> ?right_meta:string -> ?right_meta_fg:Masc_tui_core.Theme.rgb -> ?right_meta_attrs:Masc_tui_term.Attr.t -> bg_rgb:Masc_tui_core.Theme.rgb -> ?full_bleed_bg:bool -> ?image_part:Masc_tui_term.Cell_grid.document_image_part -> Masc_tui_ui.Markdown.styled_span list -> transcript_row

val single_span_row : ?rail_rgb:Masc_tui_core.Theme.rgb -> ?prefix:string -> prefix_fg:Masc_tui_core.Theme.rgb -> ?prefix_attrs:Masc_tui_term.Attr.t -> ?right_meta:string -> ?right_meta_fg:Masc_tui_core.Theme.rgb -> ?right_meta_attrs:Masc_tui_term.Attr.t -> text:string -> text_fg:Masc_tui_term.Color.rgb -> bg_rgb:Masc_tui_term.Color.rgb -> ?attrs:Masc_tui_term.Attr.t -> ?full_bleed_bg:bool -> unit -> transcript_row

val blank_row : bg_rgb:Masc_tui_core.Theme.rgb -> transcript_row

val say_in : Masc_tui_core.Say.lang -> ko:string -> en:string -> string

val concise_tool_preview : max_w:int -> string -> string

val delegate_card_spans : theme:Masc_tui_core.Theme.t -> lang:Masc_tui_core.Say.lang -> bg:Masc_tui_ui.Typography.Color.t -> width:int -> Masc_tui_store.Chat_tool_groups.delegate_summary -> Masc_tui_ui.Markdown.styled_span list

val tool_group_row : lang:Masc_tui_core.Say.lang -> theme:Masc_tui_core.Theme.t -> ?right_meta:string -> count:int -> (string * string) list -> transcript_row

val render_tool_detail_rows : theme:Masc_tui_core.Theme.t -> lang:Masc_tui_core.Say.lang -> width:int -> Masc_tui_store.Chat_tool_groups.tool_detail_section list -> transcript_row list

val markdown_rows : ?rail_rgb:Masc_tui_core.Theme.rgb -> theme:Masc_tui_core.Theme.t -> width:int -> prefix:string -> cont_prefix:string -> prefix_fg:Masc_tui_core.Theme.rgb -> bg_rgb:Masc_tui_term.Color.rgb -> ?full_bleed_bg:bool -> ?embeds:Masc_tui_ui.Markdown.embed list -> string -> transcript_row list

type scroll_window = {
  start : int;
  visible : int;
  hidden_below : int;
}
(** Viewport slice for [total] transcript rows in a pane of height [rect_h] at
    bottom-relative [scroll] offset: [start] is the 0-based first row drawn,
    [visible] is the number of transcript rows drawn above any follow cue, and
    [hidden_below] is the count of rows below [start + visible]. *)

val scroll_window : total:int -> rect_h:int -> scroll:int -> scroll_window
(** Pure SSOT scroll-window projection shared by {!draw_transcript_rows_arr}
    and {!Keeper_chat_view}. At [scroll = 0], the bottom row is flush with the
    viewport bottom; at [scroll = max 0 (total - rect_h)], [start = 0]. *)

val draw_transcript_rows_arr : Masc_tui_term.Cell_grid.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> pad_x:int -> scroll:int -> transcript_row array -> unit

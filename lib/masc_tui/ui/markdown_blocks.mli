(** The blocks of a text, one below another. *)

val lines :
  theme:Masc_tui_core.Theme.t ->
  width:int ->
  osc8:bool ->
  embeds:Markdown_inline.embed list ->
  base:Masc_tui_term.Style.t ->
  Markdown_source.t ->
  Markdown_line.t list

(** What was asked in the Code tab, and what came back: a text search, or a
    question to the language server. *)

val asked_label :
  lang:Masc_tui_core.Say.lang -> Masc_tui_protocol.Wire_infra.lsp_ask -> string

val draw_search : Code_pane.t -> unit
val draw_language_server : Code_pane.t -> unit

open Masc_tui_core
open Masc_tui_store

val title : lang:Say.lang -> Model.board_draft -> string
val keys : lang:Say.lang -> Model.inline_modal_state -> string
val hint : lang:Say.lang -> Model.board_draft -> string

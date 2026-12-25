(** The open file of the Code tab with colored source, the line of the cursor
    painted, and the names on that line while one is picked to ask about. *)

val draw : cache:Masc_tui_ui.Card.Cache.t -> Code_pane.t -> unit

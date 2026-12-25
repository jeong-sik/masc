(** What git says of the tree in the Code tab. *)

val draw_status : Code_pane.t -> unit
val draw_branches : Code_pane.t -> unit
val draw_worktrees : Code_pane.t -> unit

val draw_blame : Code_pane.t -> unit
val draw_log : Code_pane.t -> unit
(** What {!Masc_tui_store.Infra_store.code_file_answer} finds: of the active
    file, or of the whole tree when there is none. *)

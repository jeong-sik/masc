(** The last tab of the Ctrl+T drawer: the schedules, this Keeper's first. *)

val rows : Model.t -> keeper:string -> Queue_drawer_page.row list

val line :
  Masc_tui_protocol.Wire_schedules.schedule_row -> Queue_drawer_page.tone * string
(** What a schedule's row says. *)

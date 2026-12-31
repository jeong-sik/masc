open Masc_tui_protocol

val snapshot :
  goals:Wire_goals.goal list -> tasks:Wire_tasks.task list -> Wire_planning.planning_snapshot
(** What a read holds when the server has no linked Task beyond [tasks]. A test
    of a count that differs from the rows writes [linked_counts] itself. *)

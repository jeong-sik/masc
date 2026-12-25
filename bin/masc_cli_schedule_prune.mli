(** [masc schedule-prune]: deletes the schedules that ended, with their
    executions ({!Schedule_service.prune}). *)
val cmd : int Cmdliner.Cmd.t

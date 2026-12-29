(** Explicit composition adapter that linearizes one Keeper wake schedule
    creation with shutdown cleanup. It carries no process-global hook; callers
    pass this authority into [Tool_schedule.context]. *)
val run
  :  Workspace.config
  -> keeper_name:string
  -> (unit -> ('a, Schedule_service.service_error) result)
  -> ('a, Schedule_service.service_error) result
(** The callback may decline creation after admission, for instance when
    a subscription has been withdrawn while waiting for the intake. *)

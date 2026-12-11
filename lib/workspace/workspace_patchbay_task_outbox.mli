(** Transfer committed Task moves in backlog order. A failed acceptance or acknowledgement
    leaves the original input available to the next pass. *)
val drain :
  Workspace_utils_backend_setup.config ->
  accept:(Patchbay_task_input.committed -> (unit, string) result) -> (unit, string) result

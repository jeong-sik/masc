val freeze_links :
  Workspace_utils_backend_setup.config -> Masc_domain.backlog -> task_id:string ->
  (unit, string) result
(** Caller holds the backlog lock. Preserve a recovered Task link snapshot
    before admission or any subsequent assignment or unlink. *)

(** Transfer committed Task facts in backlog order. While Goal links are unreadable,
    independent creations can still cross their own checkpoint. The waiting row
    remains pending and the pass reports the read error. A failed acceptance or
    acknowledgement leaves the original input available to the next pass. *)
val drain :
  Workspace_utils_backend_setup.config ->
  accept:(Patchbay_task_input.committed -> (unit, string) result) -> (unit, string) result

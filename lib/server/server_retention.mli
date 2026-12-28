(** One pass each over the stores that would grow for as long as the server
    runs. A pass logs what it removed and what its store refused. *)

val archive_finished_tasks : Workspace.config -> days:int -> unit
(** Moves the tasks that ended more than [days] ago to [tasks-archive.json].
    The archive holds a task before the backlog drops it. A task that has not
    ended stays, whatever its age, and so do workspace messages. *)

val prune_day_files : base_path:string -> unit
(** {!Server_runtime_startup_maintenance.prune_jsonl_at_resolved_window}. *)

val maintain_compaction_stores : base_path:string -> unit
(** {!Keeper_compaction.maintain} for every Keeper with a regular compaction
    store file. Symlinks, directories, non-regular entries, and a bare suffix
    with an empty Keeper name are skipped. *)

val prune_external_activity : base_path:string -> unit

val prune_webhook_inbox : Workspace.config -> unit
(** Removes the webhooks that {!Lane_webhook_ingress_store.prune_settled} may
    after [maintenance.webhook_retention_days], without the ones
    {!Patchbay_keeper_delivery.unread_webhooks} finds. *)

val sweep_checkpoint_objects : base_path:string -> unit
(** Removes the checkpoint objects no checkpoint names. A session with a save in
    flight, and an object younger than an hour, are left. *)

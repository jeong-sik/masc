val start : sw:Eio.Switch.t -> clock:_ Eio.Time.clock -> base_path:string -> unit
(** Reads the default branch of every repository once
    ({!Repo_store.refresh_default_branches}), since only some are synced. Then
    runs {!Repo_sync.sync_all} now and again after each
    [maintenance.repo_sync_interval_sec], and logs what each repository did. *)

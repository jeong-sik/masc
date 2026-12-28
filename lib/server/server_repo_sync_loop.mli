val start : sw:Eio.Switch.t -> clock:_ Eio.Time.clock -> base_path:string -> unit
(** Runs {!Repo_sync.sync_all} now and again after each
    [maintenance.repo_sync_interval_sec], and logs what each repository did. *)

(** What runs beside the requests of a server for as long as it is up. *)

val start :
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  net:Eio_context.eio_net ->
  env:Eio_unix.Stdenv.base ->
  config:Workspace.config ->
  unit
(** Finishes what the previous server left open, then forks the watchers and
    the maintenance jobs ({!Server_periodic_jobs}) on [sw]. *)

val recover_keeper_msg_requests : base_path:string -> Keeper_msg_async.recovery_report
(** Tells the Keepers how the background runs of an earlier server process
    ended ({!Keeper_execute_background.recover}). *)

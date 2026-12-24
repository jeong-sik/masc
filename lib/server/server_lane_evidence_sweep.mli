(** Deletes the evidence of Lane Add-ons that no record leads to, while the
    server starts.

    {!Lane_addon_retained_gc.sweep_unreachable} may run only while nobody writes
    a Lane record: a record that is written during the sweep can name an old
    file, because a part of a sequence is used again with the date it has. The
    steps that build the owner state write none; the Add-ons, the Keepers and the
    reviews start later. So the sweep runs beside those steps, and the start
    waits only for what is left of it. *)

type running

val start :
  sw:Eio.Switch.t ->
  domain_mgr:_ Eio.Domain_manager.t ->
  domains:int ->
  base_path:string ->
  running
(** Starts the sweep of [base_path] on [domains] domains and returns. The caller
    holds the BasePath lease, and starts nothing that writes a Lane record before
    {!finish} returns. Once the server is told to stop
    ({!Shutdown.is_shutting_down_global}), the sweep ends at the next file. *)

val finish : running -> unit
(** Returns when the sweep has ended and its domains have, too. Logs what went.
    The sweep is a cleanup: what stops it is logged, and the start goes on.

    Only while this waits does a file of the sweep count as progress of the start
    ({!Startup_progress.beat}). Beside another step it would hide that the step
    is stuck. *)

(** Deletes the evidence of Lane Add-ons that no record leads to, while the
    server starts.

    The sweep of {!Lane_addon_retained_gc} may run only while nobody writes a
    Lane record: a record that is written during the sweep can name an old file,
    because a part of a sequence is used again with the date it has. The steps
    that build the owner state write none; the Add-ons, the Keepers and the
    reviews start later. So the sweep chooses beside those steps, and the start
    waits only for what is left of that.

    It deletes after them. A start that one of those steps refuses deletes
    nothing, so the operator can still keep what an older build handed out, or go
    back to that build with its evidence. *)

type running

val start :
  sw:Eio.Switch.t ->
  domain_mgr:_ Eio.Domain_manager.t ->
  domains:int ->
  base_path:string ->
  running
(** Starts to choose what goes from [base_path], on [domains] domains, and
    returns. Deletes nothing. The caller holds the BasePath lease, and starts
    nothing that writes a Lane record before {!finish} returns. Once the server
    is told to stop ({!Shutdown.is_shutting_down_global}), the sweep ends at the
    next file. *)

val finish : running -> unit
(** Deletes what was chosen, on as many domains, and returns when the sweep has
    ended and its domains have, too. Call it after the steps that can refuse the
    settings or the stored records. Logs what went. The sweep is a cleanup: what
    stops it is logged, and the start goes on.

    Only while this waits does a file of the sweep count as progress of the start
    ({!Startup_progress.beat}). Beside another step it would hide that the step
    is stuck. *)

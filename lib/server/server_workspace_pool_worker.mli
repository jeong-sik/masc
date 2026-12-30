(** Fixed operations of the embedded Mac helper. The client cannot supply
    a host command, a key or a download location. *)

type stage =
  | Preflight | Busy | Assets | Firecracker | Kernel | Debian | Disk
  | Worker | Image | Identity | Idle | Updating | Guest | Saving | Replaced | Restored

type progress = { stage : stage; transfer : (int * int) option }

val initial : progress
val progress_json : progress -> Yojson.Safe.t

val inspect :
  base_path:string -> selection:Managed_workspace_pool.selection -> (Yojson.Safe.t, string) result
(** The helper receives only the locally configured candidates. No guest
    channel, worker startup or host enrollment takes place during a read. *)

val prepare :
  task:Managed_workspace_pool.web_task ->
  base_path:string -> selection:Managed_workspace_pool.selection -> update:(progress -> unit) ->
  (int, string) result
(** A port is accepted only after a clean exit and a complete guest receipt. *)

type terminal_exit = Shell_closed | Guest_time_limit

val with_terminal :
  base_path:string -> selection:Managed_workspace_pool.selection ->
  worker:string -> keeper:string -> generation:string ->
  (input:Eio.Flow.source_ty Eio.Resource.t -> output:Eio.Flow.sink_ty Eio.Resource.t -> unit) ->
  (terminal_exit, string) result
(** Own the helper and its one forced-command channel for the callback.
    The selected managed worker and running guest are rechecked on both
    sides of SSH. The forced command reserves exit 124 for the shim's
    deadline. Diagnostic stderr is never a terminal output channel. *)

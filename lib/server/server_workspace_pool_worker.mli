(** Fixed operations of the embedded Mac installer. The client cannot supply
    a command, a workspace, a worker name, a key or a download location. *)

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

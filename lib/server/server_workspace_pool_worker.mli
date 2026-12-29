(** Fixed operations of the embedded Mac installer. The client cannot supply
    a command, a workspace, a worker name, a key or a download location. *)

type stage =
  | Preflight | Busy | Assets | Firecracker | Kernel | Debian | Disk
  | Worker | Image | Identity | Guest | Saving

type progress = { stage : stage; transfer : (int * int) option }

val initial : progress
val progress_json : progress -> Yojson.Safe.t

val inspect :
  base_path:string -> expected_port:int -> (Yojson.Safe.t, string) result
(** The helper projects the host and Linux measurements. No guest channel. *)

val prepare :
  base_path:string -> expected_port:int -> update:(progress -> unit) ->
  (int, string) result
(** A port is accepted only after a clean exit and a complete guest receipt. *)

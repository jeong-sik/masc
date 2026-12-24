(** The reads of requests in [Keeper_msg_async].

    [load_canonical_request] reads the record of one request under the locks
    of the request and refuses a caller other than the one that submitted it.
    [worker_ownership_resolver] tells which disk records this process runs a
    worker for.
    [Keeper_msg_async] includes this module. *)
open Keeper_msg_async_types

val load_canonical_request : base_path:string -> caller:string -> string -> load_result

type worker_ownership =
  | Runtime_owned
  | Disk_only_ownership_unknown

val worker_ownership_resolver :
  base_path:string -> entry list -> entry -> worker_ownership
(** [worker_ownership_resolver ~base_path entries] reads the pending entries
    of this process once, and answers for each of [entries] whether its worker
    runs here. *)

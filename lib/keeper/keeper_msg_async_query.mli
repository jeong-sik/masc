(** The reads of background runs. *)
open Keeper_msg_async_types

val load_canonical_request : base_path:string -> caller:string -> string -> load_result
(** A run that this process holds is answered from its row, any other one from
    its files. A caller other than the one that submitted it is refused. *)

type worker_ownership =
  | Runtime_owned
  | Disk_only_ownership_unknown

val worker_ownership_resolver
  :  base_path:string
  -> opened record list
  -> opened record
  -> worker_ownership
(** [worker_ownership_resolver ~base_path entries] reads the rows of this
    process once, and answers for each of [entries] whether it holds the run. *)

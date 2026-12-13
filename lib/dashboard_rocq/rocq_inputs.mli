(** Read the current inputs using the same names and digest domain as
    [proofs/verification_report.py]. Reads are bounded and no-follow. *)

val registry : root:string -> (string option, unit) result
val report : root:string -> string -> (string option, unit) result

type failure = Unreadable | Inventory | Changed

val verify :
  root:string -> registry:string -> Rocq_registry.suite list ->
  digest:string -> (unit, failure) result
(** Validate both sides of the inventory, read the files and recheck
    their descriptor snapshots. Concurrent edits may require a fresh read.
    No atomic snapshot of multiple mutable files is assumed. *)

(** Read the current inputs using the same names and digest domain as
    [proofs/verification_report.py]. Reads are bounded and no-follow. *)

val registry : root:string -> (string option, unit) result
val report : root:string -> string -> (string option, unit) result

type failure = Unreadable | Inventory | Changed

type capture

val capture :
  root:string -> registry:string -> Rocq_registry.suite list ->
  digest:string -> (capture, failure) result
(** Check the complete inventory and hash the bounded file contents.
    Retain file metadata for confirmation, never the source text. *)

val confirm : capture -> (unit, failure) result
(** Re-enumerate the captured root and compare descriptor snapshots.
    No atomic snapshot of multiple mutable files is assumed. *)

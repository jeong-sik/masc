(** Read the current inputs using the same names and digest domain as
    [proofs/verification_report.py]. Reads are bounded and no-follow. *)

val registry : root:string -> (string option, unit) result
val report : root:string -> string -> (string option, unit) result

type failure = Unreadable | Inventory | Changed

type directory
type entry =
  | Folder of directory
  | Source of string
  | Blocker of string

val roots : directory list
val relative : directory -> string
val members : root:string -> directory -> ((entry * Unix.stats) list, failure) result
(** One level of the same owned inventory for comparison and native
    observation. Paths are checkout-relative. Include subdirectories,
    proof and extraction files and entries that invalidate the inventory.
    The reader and observer use [Rocq_registry.control_files] directly for
    fixed paths. No source contents are read. *)

type capture

val capture :
  root:string -> registry:string -> Rocq_registry.suite list ->
  digest:Agent_core_sha256.t -> (capture, failure) result
(** Check the complete inventory and hash the bounded file contents.
    Retain file metadata for confirmation, never the source text. *)

val confirm : capture -> (unit, failure) result
(** Re-enumerate the captured root and compare descriptor snapshots.
    No atomic snapshot of multiple mutable files is assumed. *)

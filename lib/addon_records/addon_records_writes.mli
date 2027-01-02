(** The writes of a single worker action, across files and directories. *)

type t

val observe : ?fsync:(Unix.file_descr -> unit) -> (t -> 'a) -> Lane_action_laws.transfer * 'a
(** A fresh observation for the duration of the call. The default sync
    operation is [Unix.fsync]. No disk operation means [Not_attempted]. *)

val sync_staged : t option -> Unix.file_descr -> unit
(** Sync private staging bytes without declaring that an operator's file
    changed. Only for a disposable file which cannot yet be the destination.
    Publication, including the rename, must run inside {!perform}. *)

val perform :
  t option -> (fsync:(Unix.file_descr -> unit) -> ('a, 'e) result) -> ('a, 'e) result
(** Called after validation, immediately before the first possible
    mutation. All required syncs belong inside the call. An incomplete
    write stays incomplete even if a subsequent write succeeds. *)

(** The writes of a single worker action, across files and directories. *)

type t

val observe : ?fsync:(Unix.file_descr -> unit) -> (t -> 'a) -> Lane_action_laws.transfer * 'a
(** A fresh observation for the duration of the call. The default sync
    operation is [Unix.fsync]. No disk operation means [Not_attempted]. *)

val perform :
  t option -> (fsync:(Unix.file_descr -> unit) -> ('a, 'e) result) -> ('a, 'e) result
(** Called after validation, immediately before the first possible
    mutation. All required syncs belong inside the call. An incomplete
    write stays incomplete even if a subsequent write succeeds. *)

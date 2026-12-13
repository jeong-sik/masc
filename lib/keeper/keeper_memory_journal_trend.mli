(** The newest contiguous section of the ordinary memory journal.
    No log I/O occurs while stepping through decoded lines. *)
type t

val empty : t
val append : t -> Librarian_log.line -> t

val points
  :  t
  -> snapshot:(unit -> (Keeper_memory_os_current.t * Agent_core.Checkpoint_objects.digest) option)
  -> successor:(unit -> Librarian_log.commit option)
  -> (float * int) list
(** Dated counts in commit order. The snapshot callback returns [None] if
    there is no readable image. Only when a newer snapshot might anchor an
    otherwise unknown segment do we ask for a fresh tail. [None] then means
    no successor can be confirmed. Never include that later observation in
    the scanned series. *)

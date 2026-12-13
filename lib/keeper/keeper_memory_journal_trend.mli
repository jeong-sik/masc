(** The newest contiguous section of the ordinary memory journal.
    No log I/O occurs while stepping through decoded lines. *)
type t

val empty : t
val append : t -> Librarian_log.line -> t

val points
  :  t
  -> snapshot:(unit -> (Keeper_memory_os_current_types.t * Agent_core.Checkpoint_objects.digest) option)
  -> successor:(unit -> Librarian_log.commit option)
  -> (float * int) list
(** Dated counts in commit order. The private callback supplies
    the complete snapshot for replay, or [None] if unreadable or absent.
    Only when a newer snapshot might anchor an otherwise unknown segment
    do we ask for a fresh tail. [None] then means no successor can be
    confirmed. Never include that later observation in the scanned series.
    Move ordinary IDs through each change. A failed reverse step retains
    the independently known balance after that step. A failed calculation
    from an empty opening does not supply a closing count. *)

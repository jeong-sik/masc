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
    Check the IDs named by a direct write before ordinary projection
    and each loss of support against the IDs before and after the change.
    On a contradiction the reverse walk keeps only points independently
    confirmed by the available images. A conflicting rewrite timestamp
    suppresses its point. The change still affects adjacent counts.
    A failed walk from zero does not supply a closing count. *)

val closing_count
  :  Librarian_log.commit
  -> snapshot:
       (unit ->
        ( (Keeper_memory_os_current_types.t * Agent_core.Checkpoint_objects.digest) option
        , string )
        result)
  -> successor:(unit -> Librarian_log.commit option)
  -> (int option, string) result
(** Resolve the ordinary stock immediately after this commit, including
    undated commits. [Ok None] means there is no image. An image that cannot
    be read or that contradicts the journal cannot supply a balance. *)

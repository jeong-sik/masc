(** Descriptor-relative cleanup of an execution-owned tree after its writer
    has stopped. Retained parent identities authorize recovery of an already
    removed target. No links are followed and no other tree is traversed. *)
type directory =
  { path : string
  ; device : int
  ; inode : int
  ; owner_uid : int
  ; permissions : int
  }

type removal = Removed | Already_absent

val remove_observed : directory list -> (removal, string) result
(** Same chain and writer requirements as {!remove}. Distinguish a
    completed removal in this call from recovery of an absent target. *)

val remove : directory list -> (unit, string) result
(** The ordered chain starts at the canonical ownership root and ends at a
    strict descendant to remove. Every component is frozen by the producer.
    The caller excludes writers for this transaction; this is not an atomic
    POSIX compare-unlink against an unrelated writer bypassing that ownership.
    Blocking: run the whole scope on a system thread in Eio contexts.
    Partial removal or failed fsync stays an explicit error. Re-entry accepts
    only the original target identity or absence under unchanged parents. *)

val remove_temporary : parent:directory -> target:directory -> (unit, string) result
(** Remove a stopped writer's private temporary directory. Both directories
    must have been captured at creation and still be [0700]. An owned,
    read-only subdirectory inside the target can be made
    owner-writable through its held descriptor. No file mode is changed.
    Unlike {!remove}, temporary data needs no crash-durable delete. *)

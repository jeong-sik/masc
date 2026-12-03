(** Private, immutable editions of illustrations of one current memory. A
    caller verifies current access to the Keeper and the fact before use.
    Only rendered bytes and the version choice are persisted here. *)

type t
type error = Invalid_id | Missing_version | Store_failure

type inventory =
  { selected_version_id : string option
  ; versions : string list (** Oldest to newest, in publication order. *)
  }

val dirname : string
(** Private media directory relative to the effective workspace runtime root. *)

val scope : base_path:string -> keeper:string -> memory_id:string -> (t, error) result
val is_version_id : string -> bool
val list : t -> (inventory, error) result

(** Replaying a version ID preserves its original bytes and the current choice. *)
val add : t -> version_id:string -> mime_type:string -> bytes:string -> (inventory, error) result
val select : t -> version_id:string -> (inventory, error) result
val image : t -> version_id:string -> (string * string, error) result

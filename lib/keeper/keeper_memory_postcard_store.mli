(** Private, immutable editions of illustrations of one current memory. A
    caller verifies current access to the Keeper and the fact before use.
    Alongside rendered bytes and the version choice, the store retains
    reservations for image requests whose dispatch outcome is unknown. *)

type t
type error = Invalid_id | Missing_version | Scene_retired | Store_failure

type inventory =
  { selected_version_id : string option
  ; versions : string list (** Oldest to newest, in publication order. *)
  }

val dirname : string
(** Private media directory relative to the effective workspace runtime root. *)

val scenes_dirname : string
(** ["memory-scenes"], directly under [.masc]. Sibling of {!dirname} holding
    rendered scene editions in SQLite. *)

val scope : base_path:string -> keeper:string -> memory_id:string -> (t, error) result
val is_scene_revision : string -> bool
val scene_scope : base_path:string -> keeper:string -> revision:string -> (t * string, error) result
(** Private raster for one scene moment. Completed scene images share the
    per-Keeper ephemeral media budget. [Scene_retired] preserves the dispatch
    receipt after its pixels have been displaced by newer paintings. *)
val is_version_id : string -> bool
val list : t -> (inventory, error) result

type reservation
type 'a generation = Available of 'a | Completed of inventory | Outcome_unknown

val generation_status : t -> version_id:string -> (unit generation, error) result

(** Atomically reserve a fresh edition before calling the provider. An abandoned
    reservation stays on disk, so another process cannot repeat that request. *)
val reserve : t -> version_id:string -> (reservation generation, error) result

(** Only release after a definite refusal before any provider dispatch. *)
val release_before_dispatch : reservation -> (unit, error) result

(** Publish the raster and retire its exact reservation in one transaction.
    A replay returns the original edition from [generation_status] or [reserve]. *)
val complete : reservation -> mime_type:string -> bytes:string -> (inventory, error) result
val select : t -> version_id:string -> (inventory, error) result
val image : t -> version_id:string -> (string * string, error) result

(** Connects each Keeper's Librarian to the workspace's World Memory
    ({!World_memory_db}) and to the one {!World_memory_curator} fiber that writes
    it. *)

module Curator = World_memory_curator

(** Start and register the workspace's single async World Curator fiber on [sw],
    unregistering it automatically when [sw] releases. While it runs, each
    saved Wiki page ({!Tool_wiki.subscribe_page_saves}) asks for an index sync. *)
val start_workspace_curator
  :  sw:Eio.Switch.t
  -> base_path:string
  -> now:(unit -> float)
  -> on_updated:(World_memory_promotion.update -> unit)
  -> Curator.t

val find_workspace_curator : base_path:string -> Curator.t option

(** Deliver [Promote_to_world] proposals emitted by a Keeper's Librarian.
    Routes through the running async {!Curator.t} when registered, or executes
    off-domain synchronously via {!Curator.process_promotions_sync} otherwise. *)
val promote_from_librarian
  :  base_path:string
  -> keeper_id:string
  -> Librarian_lifecycle.world_promotion list
  -> unit

(** Fold World facts into the shared ledger claims their sources were just
    classified into. Routes through the running async {!Curator.t} when
    registered, or folds off-domain synchronously via
    {!Curator.fold_shared_claims_sync} otherwise. *)
val fold_shared_claims : base_path:string -> unit

(** Read-only World Memory Index snapshot injected into per-Keeper Librarian
    question to help avoid repeating a proposal. The view is scoped by
    [reads_keeper] and framed as untrusted reference material. It cannot
    establish that a claim absent from the preview is new. *)
val read_index_snapshot_for_librarian
  :  reads_keeper:(string -> bool)
  -> base_path:string
  -> World_memory_librarian_index.t option

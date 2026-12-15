(** The Tool descriptors a Keeper turn runs with, and the Skill catalog
    preparation built over them. A turn captures both once and hands the same
    values to its prompt, its executable bundle and the dashboard preview. *)

type preparation = private
  { projection : Keeper_skill_catalog.prepared
  ; catalog : Keeper_skill_catalog.t
  ; diagnostics : Keeper_skill_catalog.projection_diagnostic list
  ; inventory : Keeper_skill_inventory.t
  }
(** One immutable preparation for its original frozen source and Tool
    descriptor objects. Derived catalog, diagnostics and inventory are
    constructed once per retained projection, including across turns; the
    cache does not keep that projection alive independently of its actual
    owners. *)

type t = private
  { descriptors : Keeper_tool_descriptor.t list
  ; preparation : preparation
  }
(** What one turn captured at its start: the Tool descriptors it offers and the
    Skill catalog preparation over them. *)

val capture :
  config:Workspace.config ->
  keeper_name:string ->
  snapshot:Skill_catalog_snapshot.t ->
  t
(** Every built-in Tool descriptor followed by the descriptors of the Lane
    Add-on exports attached to [keeper_name] now, and the preparation of
    [snapshot] over them. Two captures of the same projection share one
    preparation. *)

val capture_with_exports :
  config:Workspace.config -> keeper_name:string -> snapshot:Skill_catalog_snapshot.t ->
  exports:Lane_addon_tool_export.t list -> t
(** Reuse the exact export snapshot used for a preview's diagnostics. *)

val capture_for_wake :
  config:Workspace.config -> keeper_name:string -> snapshot:Skill_catalog_snapshot.t ->
  wake:Keeper_registry_types.wake_reason -> t
(** A turn that combines different reply routes cannot select one of
    them for a fork or control a private fork on their behalf. *)

val bind :
  descriptors:Keeper_tool_descriptor.t list ->
  snapshot:Skill_catalog_snapshot.t ->
  t option ->
  preparation
(** The preparation for [descriptors] and [snapshot]: the captured one when
    it was built over the same descriptor objects and still matches
    [snapshot], otherwise a fresh one. Either way the turn's reuse is recorded
    as a [Retained_turn_surface] observation. *)

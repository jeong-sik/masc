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

val of_projection : Keeper_skill_catalog.prepared -> preparation
(** The preparation of [projection], built on first use and reused while the
    projection is alive. Two callers that ask for the same projection at once
    build it once. *)

val prepare :
  snapshot:Skill_catalog_snapshot.t ->
  descriptors:Keeper_tool_descriptor.t list ->
  preparation
(** A fresh projection of [snapshot] over [descriptors], prepared through
    {!of_projection}. *)

val retain :
  snapshot:Skill_catalog_snapshot.t ->
  descriptors:Keeper_tool_descriptor.t list ->
  preparation ->
  preparation
(** Records that a turn reused [preparation] for its surface and returns it
    unchanged. *)

val live_descriptors :
  config:Workspace.config -> keeper_name:string -> Keeper_tool_descriptor.t list
(** Every built-in Tool descriptor followed by the descriptors of the Lane
    Add-on exports attached to [keeper_name] now. A turn captures this once for
    both prompt and execution. *)

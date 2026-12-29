(** No effects are executed. The result names cables on the submitted
    document, never a group's members, an envelope or a live receipt. *)
type t

val read : Yojson.Safe.t -> (t, string) result
val uses_source : Patchbay_toml.patch_doc -> t -> bool

val choices :
  catalog:Server_patch_plan.catalog ->
  Patchbay_toml.patch_doc -> Patchbay_cable_changes.t -> Yojson.Safe.t
(** Available sources on both sides of the edit. A removed connection
    can still be tested, if the source is available to this caller. *)

val event : Server_patch_plan.catalog -> t -> (Patchbay_producer.t, string) result
(** Resolve the requested example against the current caller's catalogue. *)

type trial = Selection | Rehearsal

val preview :
  config:Workspace.config ->
  caller:Server_patch_plan_runtime.caller ->
  catalog:Server_patch_plan.catalog ->
  draft:Patchbay_toml.patch_doc ->
  trial:trial ->
  t -> (Yojson.Safe.t * Yojson.Safe.t, string) result
(** The second result is the same Task, verdict or check without the
    supplied Goal link in a [Rehearsal], JSON null for every other trial. *)

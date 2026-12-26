(** The host follows a connector or tool cable itself. The dock can check its
    two ends before a patch has all its cables, walks and judges. Saving uses
    the same projections with the owning patch attached to each name. *)

val compatible : Patchbay_first_class.out_jack -> Patchbay_first_class.in_jack -> bool

val connector_source :
  keeper:'k -> review:(Patchbay_first_class.slug -> 'w) ->
  Patchbay_first_class.out_port -> ('w, 'k) Patch_walk_laws.cable_source

val connector_target :
  keeper:'k -> host_inbox:bool ->
  Patchbay_first_class.in_port -> ('w, 'k) Patch_walk_laws.cable_target

val tool_cable :
  keeper:(string -> 'k) -> judge:(Patchbay_first_class.slug -> 'j) ->
  Patchbay_first_class.out_jack -> Patchbay_first_class.in_jack ->
  ('k, 'j) Tool_cable_laws.cable

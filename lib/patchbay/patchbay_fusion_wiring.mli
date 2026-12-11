(** Patch-local cables between the input, panel, judge and output of a
    Fusion deliberation. The outer cable addresses [fusion:<preset>]. *)
type utilities = (Patchbay_first_class.slug * Patchbay_signal.utility_spec) list

val profile_address : string -> (Patchbay_first_class.slug, string) result
val lookup_profile : policy:Fusion_policy.t -> Patchbay_first_class.slug ->
  (Fusion_policy.Validated_preset.t option, string) result
val resolve_profile : policy:Fusion_policy.t -> Patchbay_first_class.slug ->
  (Fusion_policy.Validated_preset.t, string) result

val presets : utilities:utilities -> Patchbay_first_class.slug list
val check : utilities:utilities -> cables:Patchbay_signal.cable list -> (unit, string) result
val of_patch :
  utilities:utilities -> cables:Patchbay_signal.cable list ->
  preset:Patchbay_first_class.slug -> Fusion_seat_graph.t option
(** A declared graph with all its cables removed is [Some []]. Only an
    ordinary Fusion module without declared seats is [None]. *)

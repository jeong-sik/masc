(** Named seats and their cables in one patch. *)
type utilities = (Patchbay_first_class.slug * Patchbay_signal.utility_spec) list

val presets : utilities:utilities -> Patchbay_first_class.slug list
val check :
  utilities:utilities -> cables:Patchbay_signal.cable list ->
  placed:Patchbay_first_class.module_addr list -> (unit, string) result

type t

val of_patch :
  utilities:utilities -> cables:Patchbay_signal.cable list ->
  preset:Patchbay_first_class.slug -> t
(** Capture the declaration at the same time as its cables. No later edit
    can change the participants of an event that has already arrived. *)

val preset : t -> Patchbay_first_class.slug

val plan :
  default_order:string option -> t ->
  (Fusion_seat_graph.plan, Fusion_seat_graph.error) result
(** Resolve the unnamed orders and select the seats connected to the output.
    An explicit order always keeps its own name. *)

val orders_asked : default_order:string option -> t -> string option list
(** The model order of each seat that {!plan} selects, [None] for a seat that names
    none and so takes the default one. Nothing when there is no plan. *)

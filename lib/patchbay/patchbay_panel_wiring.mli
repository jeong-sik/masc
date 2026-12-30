(** Model graph utilities and their cables in one patch. *)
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
  (Panel_seat_graph.plan, Panel_seat_graph.error) result
(** Resolve orders for calls feeding the output.
    An explicit order always keeps its own name. *)

val orders_asked : default_order:string option -> t -> string option list
(** The requested order of each selected model and comparison utility.
    [None] denotes the workspace default. Nothing when there is no plan. *)

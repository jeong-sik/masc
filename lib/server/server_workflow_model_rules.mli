(** Only the named Add-on jobs of runtime.toml. A missing table in a
    workflow is left alone. Handing an output to a walk is explicit. *)

type route = Model of Otoml.t | Patchbay of { run_id : string }
type t = { lane : Runtime_schema.addon_lane; route : route }

val of_fields : (string * Otoml.t) list -> (t list, string) result
(** Accept [runtime.addon_exact_lanes] and [[patchbay_outputs]]. Reject
    every other runtime setting and any pair named twice. *)

val of_source : Otoml.t -> (t list, string) result
(** Project just those tables from the original runtime document. *)

val render : t list -> (string, string) result
(** Native model tables, followed by explicit release requests. *)

val changes
  :  source:Otoml.t
  -> t list
  -> (Runtime_models_edit.change list, string) result
(** Read model steps with the native runtime parser, then address only
    the stated jobs through the existing model editor. *)

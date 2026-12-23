(** The lanes a Keeper's turn can dispatch through, and which runtime each
    Keeper's assignment names. *)

(** Where a lane comes from. [Declared] is an order of the settings, and a
    Keeper on it walks every candidate. [From_assignment] is the lane of one
    runtime that [Runtime.resolve_assignment] makes on the spot for the id of a
    runtime, with no failover to walk. *)
type origin =
  | Declared
  | From_assignment

type assignment_source =
  | Explicit
  | Default

val target :
  assignments:(string * string) list ->
  default:string option ->
  string ->
  assignment_source * string option
(** [target ~assignments ~default keeper] is its own [runtime.assignments]
    entry, else the route [runtime.default] names. Mirrors
    [Keeper_meta_contract.runtime_id_of_meta]. *)

val assignment_target :
  Runtime.dashboard_runtime_resolved_snapshot -> string -> assignment_source * string option
(** {!target} of the settings the server runs: the route a keeper's turn is
    given. *)

val operator_keeper_names :
  assignments:(string * string) list -> config:Workspace.config -> string list
(** The union of the explicit assignment keys, the Keeper registry and the
    declared Keepers, without the Keepers of people. A Keeper that has not been
    turned on yet is in it. *)

val dispatchable_lanes :
  keeper_names:string list ->
  Runtime.dashboard_runtime_resolved_snapshot ->
  (Runtime_lane.t * origin) list
(** The orders, then the lanes [Runtime.resolve_assignment] makes on the spot. *)

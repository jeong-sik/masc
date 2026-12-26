(** What a package declares, and what a specific installation is wired to.
    Read-only projections. None of these fields enter the execution revision. *)

val preview : Lane_addon_types.package -> Yojson.Safe.t
(** A package on its own has no installation address or saved connections. *)

val unresolved : Lane_addon_config.declaration -> Yojson.Safe.t
(** Only the package metadata already visible in the operator's inventory.
    An unresolved input cannot establish who may see the wiring. *)

val installation :
  declaration:Lane_addon_config.declaration ->
  peers:Lane_addon_config.declaration list ->
  observation:(string * Lane_addon_types.output) option ->
  patchbay:Patchbay_addon_impact.t ->
  subscriptions:Lane_addon_subscription.subscription list ->
  schedules:string list ->
  operator:bool ->
  complete:bool ->
  Yojson.Safe.t
(** The caller supplies only peers, subscriptions and schedule IDs this
    reader may see. [schedules] are the nonterminal requests targeting
    this installation. Only the operator gets webhook addresses.
    [observation] pairs a matching live worker with its committed rows. *)

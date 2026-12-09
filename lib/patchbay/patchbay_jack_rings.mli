(** Whether an out jack can ring. [Query.patchbay] gives this one answer for
    an offered jack ([PatchbayOutJack.produced]) and for the jack a cable
    starts from ([PatchbayCable.fromJackProduced])
    ([docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md] §7.2).

    A jack rings in one of three ways.
    - An observer publishes an event the jack hears
      ({!Patchbay_producer.produces}).
    - The engine sends a signal of its own on it: the stall notice a Keeper's
      or a group's [out.stalled] hears, and what a Join, a Gate or a Switch
      passes on [out.fire] or [out.branch:<name>].
    - An add-on's observer publishes it, and only for an add-on the server
      runs that declares the output or the action the jack names.

    A jack the cable grammar refuses does not ring. *)

type installed_addon = {
  run_id : string;
  installation_id : string;
  outputs : string list;  (** The output ids its package declares. *)
  actions : string list;  (** The action ids it exposes. *)
}
(** An add-on the server runs: its declaration is present and enabled. The
    caller reads the declarations; this module only compares names. *)

(** Where the events of a jack would come from. *)
type source =
  | Observer  (** A {!Patchbay_producer.t} constructor. *)
  | Engine  (** The engine: a stall notice or a utility's output. *)
  | Addon_output of string  (** The add-on's observer, for this output. *)
  | Addon_action of string  (** The add-on's observer, for this action. *)
  | Addon_any  (** The add-on's observer, for any output or action. *)

val source : Patchbay_first_class.out_jack -> source
(** Decided for each port with no wildcard, so a new port does not compile
    until it names its source. [out.all] is {!Addon_any} on an add-on and
    {!Observer} on any other module. *)

val can_ring :
  installed:installed_addon list ->
  ?utilities:(Patchbay_first_class.slug * Patchbay_first_class.utility_kind) list ->
  Patchbay_first_class.out_jack ->
  bool
(** [true] when [jack] passes {!Patchbay_first_class.validate_out_jack} and
    its {!source} can send.
    - {!Observer}: {!Patchbay_producer.produces}.
    - {!Engine}: always. With [utilities], a utility jack must name a
      declared utility and a Switch branch a declared branch.
    - An add-on source: {!Patchbay_producer.produces}, and an [installed]
      add-on with the jack's run id and installation id declares the output,
      the action, or for {!Addon_any} at least one of either. *)

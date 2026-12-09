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
      runs that announces the output or takes actions.

    A jack the cable grammar refuses does not ring. *)

type installed_addon = {
  run_id : string;
  installation_id : string;
  outputs : string list;
      (** The outputs whose commits the add-on announces: its package's
          outputs. An exact output is not announced. *)
  acts : bool;
      (** Whether it takes actions: its package names an action tool. Any
          action id can then complete, since the id is the one an [in.act]
          cable sends. *)
}
(** An add-on the server runs, as the caller reads its declarations: present
    and enabled. A declaration the runtime refuses to attach still counts. *)

(** Where the events of a jack would come from. *)
type source =
  | Observer  (** A {!Patchbay_producer.t} constructor. *)
  | Engine  (** The engine: a stall notice or a utility's output. *)
  | Addon_output of string  (** The add-on's observer, for this output. *)
  | Addon_action  (** The add-on's observer, for an action it completed. *)
  | Addon_any  (** The add-on's observer, for any output or action. *)

val source : Patchbay_first_class.out_jack -> source
(** Decided for each port with no wildcard, so a new port does not compile
    until it names its source. [out.all] is {!Addon_any} on an add-on and
    {!Observer} on any other module. *)

val can_ring :
  installed:installed_addon list ->
  utilities:(Patchbay_first_class.slug * Patchbay_first_class.utility_kind) list ->
  Patchbay_first_class.out_jack ->
  bool
(** [true] when [jack] passes {!Patchbay_first_class.validate_out_jack} with
    [utilities] and its {!source} can send. [utilities] are those of the
    patch the jack is in, so a utility jack must name a declared utility and
    a Switch branch a declared branch; a jack outside a patch passes [[]].
    - {!Observer}: {!Patchbay_producer.produces}.
    - {!Engine}: always.
    - An add-on source: {!Patchbay_producer.produces}, and an [installed]
      add-on with the jack's run id and installation id announces the
      output, takes actions, or for {!Addon_any} does either. *)

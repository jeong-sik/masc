(** Whether an out jack can ring. [Query.patchbay] gives this one answer for
    an offered jack ([PatchbayOutJack.produced]) and for the jack a cable
    starts from ([PatchbayCable.fromJackProduced])
    ([docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md] §7.2).

    A jack rings in one of four ways.
    - An observer publishes an event the jack hears
      ({!Patchbay_producer.produces}).
    - The engine's sample-hold stalls a cable and sends the stall notice a
      Keeper's or a group's [out.stalled] hears.
    - A Join, a Gate or a Switch passes on what a cable of its patch brings
      it, on [out.fire] or [out.branch:<name>].
    - An add-on's observer publishes it, and only for an add-on the server
      runs that announces the output or takes actions. Inside a patch an
      action completes only when a cable of that patch asks for it.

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
  | Stall_notice  (** The engine's stall notice, on [out.stalled]. *)
  | Utility_output  (** What a utility passes on: [out.fire], a branch. *)
  | Addon_output of string  (** The add-on's observer, for this output. *)
  | Addon_action of string
      (** The add-on's observer, for the action with this id. *)
  | Addon_any  (** The add-on's observer, for any output or action. *)

val source : Patchbay_first_class.out_jack -> source
(** Decided for each port with no wildcard, so a new port does not compile
    until it names its source. [out.all] is {!Addon_any} on an add-on and
    {!Observer} on any other module. *)

(** Where the jack is asked about. *)
type place =
  | Outside_patch
      (** An offered jack no patch holds yet. No utility is declared there,
          and an add-on's action completes whenever the add-on acts. *)
  | In_patch of {
      utilities : (Patchbay_first_class.slug * Patchbay_signal.utility_spec) list;
      cables : Patchbay_signal.cable list;
    }  (** The utilities and cables of the patch the jack is in. *)

val can_ring :
  installed:installed_addon list -> place -> Patchbay_first_class.out_jack -> bool
(** [true] when the jack passes {!Patchbay_first_class.validate_out_jack}
    with the place's utilities and its {!source} can send.
    - {!Observer}: {!Patchbay_producer.produces}.
    - {!Stall_notice}: always.
    - {!Utility_output}: a cable of the patch that rings brings the utility
      something. A Gate or a Switch needs one on [in.trigger]; a Join needs
      one on each of its slots and at least one slot. A Gate whose condition
      is shut by its constants never fires, and a cable whose gate is shut
      by its constants carries nothing.
    - An add-on source: {!Patchbay_producer.produces}, and an [installed]
      add-on with the jack's run id and installation id announces the
      output or takes actions. In a patch, [out.action_completed:<id>] also
      needs a cable of the patch that rings into the add-on's [in.act:<id>],
      and {!Addon_any} counts the add-on's actions only then.

    The patch's answers are the least ones: everything starts silent and a
    jack rings once a cable that rings reaches it, so utilities that only
    feed one another stay silent. Apply [can_ring] to a place once and ask
    it about every jack there: the patch is walked once per application. *)

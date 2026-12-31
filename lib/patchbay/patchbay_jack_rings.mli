(** Whether an out jack can ring. [Query.patchbay] gives this one answer for
    an offered jack ([PatchbayOutJack.produced]) and for the jack a cable
    starts from ([PatchbayCable.fromJackProduced]).

    A jack rings in one of three ways.
    - An observer publishes an event the jack hears
      ({!Patchbay_producer.produces}).
    - A Gate or a Switch passes on what a cable of its patch brings it, on
      [out.fire] or [out.branch:<name>].
    - An add-on's observer publishes it, and only for an add-on the server
      runs that announces the output or takes actions. Inside a patch an
      action completes only when a cable asks for it.

    The answer may say a jack rings when it never does. Except for the
    completion of an action already in flight, it does not say a jack is
    silent when the engine rings it. An action sent before its [in.act]
    cable was removed, or before the patch that asked for it was turned off,
    still completes once, and so does a completion re-emitted after a
    restart ([Patchbay_addon_chain.Reemit_action_completed]). The answer
    reads the cables as they stand and calls that completion silent.

    A jack the cable grammar refuses does not ring. *)

type action_ports = Package_actions | Webhook_actions of string list

type installed_addon = {
  run_id : string;
  installation_id : string;
  outputs : string list;
      (** The outputs whose commits the add-on announces: its package's
          outputs. An exact output is not announced. *)
  walk_exact : string list;
      (** The exact outputs whose requests ring: the ones without a table in
          runtime.toml, so that no model slot answers them. *)
  actions : action_ports;
      (** An ordinary package action tool accepts the action ID in its cable.
          An installation without that tool accepts only its declared host
          webhook ports; other exported plugin tools have separate callers. *)
}
(** An add-on the server runs, as the caller reads its declarations: present
    and enabled. A declaration the runtime refuses to attach still counts. *)

(** Where the events of a jack would come from. *)
type source =
  | Observer  (** A {!Patchbay_producer.t} constructor. *)
  | Connector_path
      (** [out.connector_message] or [out.connector_answer]: the host fills it for
          each connector message or answer and follows its cable itself, routing
          no event. *)
  | Owner_mention
      (** [out.owner_mention]: the host follows its cable itself for each post
          that calls the Keeper's owner. *)
  | Tool_input
      (** [out.tool_input]: the Gate follows its cable itself for each tool call
          that reaches it (RFC a-patch-chooses-what-sits-in-an-agent-core-hook
          §2.3). *)
  | Utility_output  (** What a utility passes on: [out.fire], a branch. *)
  | Addon_output of string  (** The add-on's observer, for this output. *)
  | Addon_exact of string
      (** [out.exact:<output>]. The host sends an event for a request of this
          output when no lane table answers it. *)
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
      patch : Patchbay_toml.patch_doc;
          (** The patch the jack is in, read as if it were on: a patch that
              is off answers what could ring once it is on. *)
      others : Patchbay_toml.patch_doc list;
          (** The patches stored beside it. An entry with [patch]'s id is
              its stored copy and is not read. *)
    }

val can_ring :
  installed:installed_addon list -> place -> Patchbay_first_class.out_jack -> bool
(** [true] when the jack passes {!Patchbay_first_class.validate_out_jack}
    with the place's utilities and walks and its {!source} can send.
    - {!Observer}: {!Patchbay_producer.produces}. A panel or walk must be
      declared in this patch. This includes the panel's [out.all]. Whether
      a cable starts the panel or walk is not asked.
    - {!Connector_path} and {!Owner_mention}: always. Whether the Keeper has a
      Slack app, a guest or a turn that answers one is not asked.
    - {!Utility_output}: a cable of the patch that rings brings the utility
      something on [in.trigger]. A Gate whose condition is shut by its
      constants never fires, and a cable whose gate is shut by its constants
      carries nothing.
    - An add-on source: {!Patchbay_producer.produces}, and an [installed]
      add-on with the jack's run id and installation id announces the
      output or takes actions. In a patch, [out.action_completed:<id>] also
      needs a cable into the add-on's [in.act:<id>], and {!Addon_any} counts
      the add-on's actions only then. The cable is one of [patch], or of an
      enabled patch in [others]; its patch has operator authority, since
      the engine sends an act only from such a patch, and every patch the
      engine runs hears the completion. Whether the cable's start rings is
      not asked.

    Apply [can_ring] to a place once and ask it about every jack there: the
    patch is walked once per application, in time linear in its utilities
    and cables. *)

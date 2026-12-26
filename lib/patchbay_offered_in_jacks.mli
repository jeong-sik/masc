(** The in jacks a reader may wire outside any patch, the jacks of one module,
    and the ports of every module but the tools and the add-ons, from one
    {!Patchbay_offered_jacks.load}.

    The person's MCP tool [masc_my_patch_jacks] ({!Server_person_patches})
    answers from here. An in jack is one the grammar takes at the module
    ({!Patchbay_first_class.validate_in_jack}). A save still checks the
    cable as a whole, so a cable into an offered jack can be refused. *)

type in_jack_view = {
  in_jack : Patchbay_first_class.in_jack;
  authority : Patchbay_first_class.port_authority;
      (** Whose patch may save a cable into it. *)
}

(** An in port that takes a number the writer picks. *)
type in_jack_form =
  | Group_quorum of Patchbay_first_class.module_addr
      (** [<group>.in.quorum:<k>]: the event goes to [k] members of the
          group, [k] at least 1. *)

val in_jack_form_to_string : in_jack_form -> string
(** The form as a cable names it, with [<k>] for the number, e.g.
    ["group:review.in.quorum:<k>"]. *)

(** A jack is written as its module, a dot and its port. These write the
    port: ["out.turn_closed"], ["in.inbox"], ["in.quorum:<k>"]. *)

val out_port_to_string : Patchbay_first_class.out_port -> string
val in_port_to_string : Patchbay_first_class.in_port -> string
val in_port_form_to_string : in_jack_form -> string

val in_jack_form_authority : in_jack_form -> Patchbay_first_class.port_authority

(** The constructors of {!Patchbay_first_class.in_port} without their
    parameters. The offer asks the grammar about each kind in
    {!all_of_in_port_kind}. *)
type in_port_kind =
  | Kind_keeper_inbox
  | Kind_group_dispatch_one
  | Kind_group_route_owner
  | Kind_group_broadcast
  | Kind_group_quorum
  | Kind_fusion_deliberate
  | Kind_addon_refresh
  | Kind_addon_act
  | Kind_utility_trigger
  | Kind_walk_run
  | Kind_connector_turn
  | Kind_connector_reply
  | Kind_tool_run

val all_of_in_port_kind : in_port_kind list
(** Every kind, derived from the type ([ppx_enumerate]). The list has no
    promised order. *)

val kind_of_in_port : Patchbay_first_class.in_port -> in_port_kind
(** The kind of a port. It names every constructor of [in_port] and has no
    wildcard, so a new constructor does not compile until it has a kind.
    The new kind is then in {!all_of_in_port_kind}, and the offer cannot
    skip it: what the offer does with a kind is a match with no wildcard
    either. *)

(** The jacks a cable may name at one module. *)
type jacks = {
  out_jacks : Patchbay_offered_jacks.out_jack_view list;
  in_jacks : in_jack_view list;
      (** Every in jack that takes no number: the ports without a parameter
          the grammar takes at the module, with no utility and no walk
          declared, in {!Patchbay_first_class.compare_in_port} order. An
          add-on's [refresh] and [act:<action>] are not asked: they are its
          [addon_in_jacks], after its other ports. *)
  in_jack_forms : in_jack_form list;
      (** The quorum of a module that takes one, as a form. *)
}

(** Resolve the in ports from the grammar for a single declared module.
    The supplied view determines its outputs, including silent ones. *)
val jacks_of_module : Patchbay_offered_jacks.module_port_view -> jacks

(** Modules with the same ports: a jack of one is a jack of each other, with
    the other module in its place. *)
type module_group = {
  modules : Patchbay_first_class.module_addr list;  (** At least one. *)
  jacks_of_first : jacks;
}

val module_groups : Patchbay_offered_jacks.t -> module_group list
(** The [modules] of the reading but the finished Goals, each in one group. A
    group per kind of module, as the grammar takes the same ports at every
    module of a kind: another Keeper adds an address to a group and no port.
    In the order of the reading, a group where its first module is. *)

val finished_goals : Patchbay_offered_jacks.t -> Patchbay_first_class.module_addr list
(** The Goals among [modules] that are completed or dropped. A cable from one
    sends nothing more unless the Goal is reopened, so a reader is told of
    them apart. *)

val addon_modules : Patchbay_offered_jacks.t -> Patchbay_first_class.module_addr list
(** The add-ons, a turned off one too. Each has its own ports ({!jacks_at}). *)

val tool_names : Patchbay_offered_jacks.t -> string list
(** The tools of [tools], by name. A tool module has no in jack and at most
    four out jacks ({!jacks_at}). *)

val jacks_at :
  Patchbay_offered_jacks.t -> Patchbay_first_class.module_addr -> jacks option
(** The jacks of one module of [modules], [tools] or [addons]. [None] when
    the reading offers no such module. *)

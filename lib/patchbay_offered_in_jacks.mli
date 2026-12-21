(** The in jacks a reader may wire outside any patch, and the jacks of one
    module or of every module but the tools, from one
    {!Patchbay_offered_jacks.load}.

    The person's MCP tool [masc_my_patch_jacks] ({!Server_person_patches})
    answers from here. An in jack is one the grammar takes at the module
    ({!Patchbay_first_class.validate_in_jack}). A save still checks the
    cable as a whole, so a cable into an offered jack can be refused. *)

type in_jack_view = {
  in_jack : Patchbay_first_class.in_jack;
  operator_only : bool;
      (** {!Patchbay_first_class.requires_operator_authority_in_port}: only a
          patch with operator authority saves a cable into it. *)
}

(** An in port that takes a number the writer picks. *)
type in_jack_form =
  | Group_quorum of Patchbay_first_class.module_addr
      (** [<group>.in.quorum:<k>]: the event goes to [k] members of the
          group, [k] at least 1. *)

val in_jack_form_to_string : in_jack_form -> string
(** The form as a cable names it, with [<k>] for the number, e.g.
    ["group:review.in.quorum:<k>"]. *)

val in_jack_form_operator_only : in_jack_form -> bool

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
  | Kind_guest_reply

val all_of_in_port_kind : in_port_kind list
(** Every kind, derived from the type ([ppx_enumerate]). The list has no
    promised order. *)

val kind_of_in_port : Patchbay_first_class.in_port -> in_port_kind
(** The kind of a port. It names every constructor of [in_port] and has no
    wildcard, so a new constructor does not compile until it has a kind.
    The new kind is then in {!all_of_in_port_kind}, and the offer cannot
    skip it: what the offer does with a kind is a match with no wildcard
    either. *)

(** The jacks a cable may name at one module, or at many. *)
type jacks = {
  out_jacks : Patchbay_offered_jacks.out_jack_view list;
  in_jacks : in_jack_view list;
      (** Every in jack that takes no number. For a module, the ports without
          a parameter the grammar takes there, with no utility and no walk
          declared, in {!Patchbay_first_class.compare_in_port} order. An
          add-on's [refresh] and [act:<action>] are not asked: they are its
          [addon_in_jacks], after its other ports. *)
  in_jack_forms : in_jack_form list;
      (** The modules that take a quorum, as forms. *)
}

val jacks_except_tools : Patchbay_offered_jacks.t -> jacks
(** The jacks of [modules] and of the add-ons, in that order. A tool module
    has no in jack and at most four out jacks, so a reader asks for one tool
    by name ({!jacks_at}); {!tool_names} lists them. An add-on that is
    turned off is listed with its jacks too. *)

val tool_names : Patchbay_offered_jacks.t -> string list
(** The tools of [tools], by name. *)

val jacks_at :
  Patchbay_offered_jacks.t -> Patchbay_first_class.module_addr -> jacks option
(** The jacks of one module of [modules], [tools] or [addons]. [None] when
    the reading offers no such module. *)

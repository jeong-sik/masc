(** The jacks a reader may wire outside any patch, and what was read to name
    them.

    GraphQL [patchbay] ({!Graphql_patchbay}) and the person's MCP tool
    [masc_my_patch_jacks] ({!Server_person_patches}) both call {!load} with the
    reader's access, so both name the same out jacks. Each jack is built and
    checked by the grammar a save uses ({!Patchbay_first_class}), so a jack
    the grammar refuses is not offered. *)

type out_jack_view = {
  jack : Patchbay_first_class.out_jack;
  produced : bool;
      (** [true] when something sends on the jack outside a patch
          ({!Patchbay_jack_rings.can_ring}). *)
}

type tool_category =
  | Toolcat_plan
  | Toolcat_operator
  | Toolcat_runtime
  | Toolcat_run
  | Toolcat_agent
  | Toolcat_task
  | Toolcat_state
  | Toolcat_control
  | Toolcat_timeline
  | Toolcat_schedule
  | Toolcat_code
  | Toolcat_misc
  | Toolcat_wiki
  | Toolcat_external
  | Toolcat_inline
  | Toolcat_keeper_task
  | Toolcat_goal
  | Toolcat_board
  | Toolcat_keeper
  | Toolcat_mcp
  | Toolcat_tool

val all_of_tool_category : tool_category list

type tool_port_view = {
  tool_name : string;
  category : tool_category;
  tool_out_ports : string list;
  tool_out_jacks : out_jack_view list;
}

type addon_port_view = {
  run_id : string;
  installation_id : string;
  addon_enabled : bool;
  addon_title : string;
  addon_description : string option;
      (** The package manifest's [interface.presentation] description, the
          same text the package catalog lists. [None] when the package writes
          none. *)
  outputs : string list;
  actions : string list;
  input_actions : string list;
      (** The actions used by both individual input jacks and card docking. *)
  addon_in_jacks : Patchbay_first_class.in_jack list;
      (** [refresh], unless the package is the dedicated [webhook] package,
          then [act:<action>] for each of [input_actions]. *)
  addon_in_ports : string list;  (** [addon_in_jacks] as a cable names them. *)
  addon_out_ports : string list;
  addon_out_jacks : out_jack_view list;
}

val offered_out_jack_view :
  ?utilities:(Patchbay_first_class.slug * Patchbay_first_class.utility_kind) list ->
  rings:(Patchbay_first_class.out_jack -> bool) ->
  Patchbay_first_class.module_addr ->
  Patchbay_first_class.out_port ->
  out_jack_view option
(** The jack of [owner] on [port], or [None] when the grammar refuses it.
    [rings] is {!Patchbay_jack_rings.can_ring} applied to the place the jack
    is in. [utilities] are those of the patch the jack is in; a jack outside
    a patch names none. *)

val rings_outside_patch :
  installed:Patchbay_jack_rings.installed_addon list ->
  Patchbay_first_class.out_jack ->
  bool
(** How a jack outside any patch rings, for the add-ons in [installed]. *)

val offered_out_jacks_of_owner :
  rings:(Patchbay_first_class.out_jack -> bool) ->
  Patchbay_first_class.module_addr ->
  out_jack_view list
(** The jacks of a module that is not a tool or an add-on: each port of a
    domain, Keeper, group, goal or fusion the grammar takes at [owner]. *)

val load_available_tools :
  rings:(Patchbay_first_class.out_jack -> bool) ->
  addon_names:string list ->
  tool_port_view list
(** Every registered tool and every tool in [addon_names], by name, each
    with the jacks the grammar takes. The registered part is kept while the
    tool registry publishes the same tools. *)

type visible_declarations
(** The add-on declarations a reader's access lets it read. *)

val load_addon_config :
  base_path:string -> config_root:string -> Lane_addon_config.snapshot
(** The declaration directory as the runtime reads it. A load with an
    [Unreadable] issue is incomplete ({!Lane_addon_config.load}): an add-on it
    lacks may still be installed. *)

val visible_declarations :
  access:Lane_addon_sources.access ->
  Lane_addon_config.declaration list ->
  visible_declarations

val visible_addon_tools : visible_declarations -> string list
(** The tools the enabled visible add-ons export. *)

val installed_addons :
  visible_declarations -> Patchbay_jack_rings.installed_addon list
(** The add-ons the server runs that the reader may see: the enabled visible
    declarations. A disabled one has no worker, so its jacks do not ring. *)

val addon_port_views :
  rings:(Patchbay_first_class.out_jack -> bool) ->
  visible_declarations ->
  addon_port_view list
(** Each visible add-on with its in and out jacks, sorted by run id and then
    installation id. *)

val operator_fusion_policy :
  base_path:string ->
  Lane_addon_sources.access ->
  (Fusion_policy.t, string) result
(** The Fusion policy for the operator's configuration. Any other access
    reads Fusion as disabled. *)

val fusion_profiles :
  (Fusion_policy.t, string) result -> Patchbay_first_class.slug list
(** The profile addresses of an enabled policy's presets. *)

(** One reading of what the offer is built from, and the offer. *)
type t = {
  addon_config : Lane_addon_config.snapshot;
      (** With the issues of the declarations that could not be read. *)
  visible : visible_declarations;
  installed : Patchbay_jack_rings.installed_addon list;
  keeper_profiles : Keeper_types_profile.keeper_profile_snapshot;
  configured_keepers : string list;
  group_scan : Keeper_group_config.directory_scan;
  groups : Keeper_group_config.t list;
      (** The groups of [group_scan] that read, in its order. *)
  goals : Goal_store.goal list;  (** [[]] when the Goal store cannot be read. *)
  fusion_policy : (Fusion_policy.t, string) result;
  modules : Patchbay_first_class.module_addr list;
      (** The modules outside a patch that are not tools or add-ons: the
          tasks, goals, verifier and board domains, the Fusion profiles, the
          configured Keepers, the groups that read and each goal. *)
  tools : tool_port_view list;
  addons : addon_port_view list;
  out_jacks : out_jack_view list;
      (** The jacks of [modules], then of [tools], then of [addons]. *)
}

val load : config:Workspace_utils.config -> access:Lane_addon_sources.access -> t
(** Reads the add-on declarations, the Keeper profiles, the groups, the Goal
    store and, for the operator, the Fusion policy, once each, and offers
    their jacks. The add-ons, and so their jacks and tools, are those
    [access] may see. *)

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

(** The jacks a cable may name at one module, or at many. *)
type jacks = {
  out_jacks : out_jack_view list;
  in_jacks : in_jack_view list;
      (** Every in jack that takes no number. For a module, the ports without
          a parameter the grammar takes there, with no utility and no walk
          declared. An add-on's [refresh] and [act:<action>] are not asked:
          they are its [addon_in_jacks], after its other ports. *)
  in_jack_forms : in_jack_form list;
      (** The modules that take a quorum, as forms. *)
}

val jacks_except_tools : t -> jacks
(** The jacks of [modules] and of the add-ons, in that order. A tool module
    has no in jack and at most four out jacks, so a reader asks for one tool
    by name ({!jacks_at}); {!tool_names} lists them. *)

val tool_names : t -> string list
(** The tools of [tools], by name. *)

val jacks_at : t -> Patchbay_first_class.module_addr -> jacks option
(** The jacks of one module of [modules], [tools] or [addons]. [None] when
    the reading offers no such module. *)

(** The jacks a reader may wire outside any patch, and what was read to name
    them.

    GraphQL [patchbay] ({!Graphql_patchbay}) and the person's MCP tool
    [masc_my_patch_jacks] ({!Server_person_patches}) both call {!load} with the
    same reader, so both name the same out jacks. The in jacks are named
    from the load by {!Patchbay_offered_in_jacks}. Each jack is built and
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

(** A module outside a patch that is neither a tool nor an add-on. *)
type module_port_view = {
  module_addr : Patchbay_first_class.module_addr;
  finished : bool;
      (** A completed or dropped Goal. Its jacks send nothing more unless the
          Goal is reopened, which sends on [out.executing] again. [false] for
          every other module. *)
  module_out_jacks : out_jack_view list;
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

val out_jack_authority :
  Patchbay_first_class.out_jack -> Patchbay_first_class.port_authority
(** Whose patch may save a cable from it. The wiring laws let
    [out.connector_message] and [out.connector_answer] go only to the same Keeper's
    [in.connector_turn] and [in.connector_reply] ({!Patchbay_wiring}), so they ask
    what those ports ask ({!Patchbay_first_class.val-port_authority}), and
    [out.tool_input] what [in.tool_run] asks. [out.owner_mention] is an
    operator's to wire. *)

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
    domain, Keeper, group, goal, fusion, sub-board or schedule the grammar
    takes at [owner]. *)

val load_available_tools :
  rings:(Patchbay_first_class.out_jack -> bool) ->
  addon_names:string list ->
  tool_port_view list
(** Every registered tool and every tool in [addon_names], by name, each
    with the jacks the grammar takes. The registered part is kept while the
    tool registry publishes the same tools. *)

val offered_in_jack :
  Patchbay_first_class.module_addr ->
  Patchbay_first_class.in_port ->
  Patchbay_first_class.in_jack option
(** The jack of [target] on [port], or [None] when the grammar refuses it
    ({!Patchbay_first_class.validate_in_jack}, with no utility and no walk
    declared). *)

type visible_declarations = private {
  visible_rows : Lane_addon_config.declaration list;
  operator : bool;
}
(** The declarations and scope of one listing. Keep the scope with the
    rows so an inspection cannot take its ports from a different reader. *)

val load_addon_config :
  base_path:string -> config_root:string -> Lane_addon_config.snapshot
(** The declaration directory as the runtime reads it. A load with an
    [Unreadable] issue is incomplete ({!Lane_addon_config.load}): an add-on it
    lacks may still be installed. *)

val visible_declarations :
  reader:Lane_addon_visibility.reader ->
  Lane_addon_config.declaration list ->
  visible_declarations

val visible_addon_tools : visible_declarations -> string list
(** The tools the enabled visible add-ons export. *)

val installed_addons :
  visible_declarations -> Patchbay_jack_rings.installed_addon list
(** The add-ons the server runs that the reader may see: the enabled visible
    declarations. A disabled one has no worker, so its jacks do not ring. *)

val package_ports :
  Lane_addon_types.package ->
  Patchbay_first_class.in_port list * Patchbay_first_class.out_port list
(** The ports a package offers before installation, with no webhook bindings
    and no address. Offered outputs need not yet have a producer. *)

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

val patchbay_schedules :
  Workspace_utils.config ->
  reader:Keeper_access.caller ->
  (string list, Schedule_store.read_error) result
(** The ids of the schedules a cable may start from, sorted: [reader] may read
    the schedule, it has not ended, and each time it is due it sends a tick to
    [out.tick] ([Keeper_wake_to_patchbay]). *)

(** A store {!load} reads modules from and could not read, so [modules] lacks
    what the store holds. *)
type unread_store =
  | Goals
  | Schedules
  | Sub_boards

val unread_store_to_string : unread_store -> string
(** ["goals"], ["schedules"] or ["sub_boards"]. *)

(** One reading of what the offer is built from, and the offer. *)
type t = {
  addon_config : Lane_addon_config.snapshot;
      (** With the issues of the declarations that could not be read. *)
  installed : Patchbay_jack_rings.installed_addon list;
  keeper_profiles : Keeper_types_profile.keeper_profile_snapshot;
  configured_keepers : string list;
  schedules : (string * string option) list;
      (** The readable schedule ids and their recorded wake recipients,
          from the very same read that supplies the schedule modules. *)
  group_scan : Keeper_group_config.directory_scan;
  groups : Keeper_group_config.t list;
      (** The groups of [group_scan] that read, in its order. *)
  goals : Goal_store.goal list;
      (** [[]] when the Goal store cannot be read; [unread_stores] says so. *)
  fusion_policy : (Fusion_policy.t, string) result;
  unread_stores : unread_store list;
  modules : module_port_view list;
      (** The tasks, goals, verifier and board domains, the Fusion profiles,
          the configured Keepers, the groups that read, each goal, each
          sub-board and the {!patchbay_schedules} of the reader. *)
  tools : tool_port_view list;
  addons : addon_port_view list;
  out_jacks : out_jack_view list;
      (** The jacks of [modules], then of [tools], then of [addons]. *)
}

val load :
  config:Workspace_utils.config ->
  reader:Lane_addon_visibility.reader ->
  t
(** Reads the add-on declarations, the Keeper profiles, the groups, the Goal
    store, the sub-boards, the schedules and, for the operator, the Fusion
    policy, once each, and offers their jacks. The add-ons, and so their jacks
    and tools, and the schedules are those [reader] may read. *)

(** A file the reading refused, by its id or file name. [detail] can name
    host paths. *)
type refused_file = {
  id_or_file : string;
  reason : Patchbay_toml.refused_reason;
  detail : string;
}

val refused_groups :
  config_root:string -> Keeper_group_config.directory_scan -> refused_file list
(** The groups folder when it cannot be read, named by its host path; then
    each [.toml] file whose name is not a group id; then each group file
    that does not read, by its id, in the order of the scan. *)

(** An add-on declaration issue as a refused file. *)
type refused_addon = {
  addon_issue : Lane_addon_config.issue;
      (** [id] is [None] when the issue names no add-on. [source_path] is
          the host path of the declaration file. *)
  addon_reason : Patchbay_toml.refused_reason;
}

val refused_addons :
  access:Lane_addon_sources.access -> Lane_addon_config.snapshot -> refused_addon list
(** What the declaration load refused or could not read. The operator reads
    every issue but a reconciliation notice, which names no refused file.
    Another reader reads only the files that could not be read: which add-on
    an invalid or duplicate file would have been cannot be checked against
    what that reader may see. *)

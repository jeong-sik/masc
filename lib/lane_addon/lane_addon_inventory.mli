(** The instances of a workspace, those that run and those only their saved records name, and what became of each declaration. *)

(** Live operator-only declarations that opted in to shared folders. Use
    only on administrator paths, never as a worker-supplied identity. *)
val storage_installations : config:Workspace.config -> Keeper_storage.lane list

module String_set : Set.S with type elt = string and type t = Set.Make (String).t

type held = {
  running : String_set.t;  (** The instances this process runs. *)
  recovering : String_set.t;  (** Those whose cleanup it is running. *)
}

val held : Lane_addon_instance.manager -> held
(** As they are at this moment, on the owner domain. A reading is laid against
    the ones taken after it: they hold every instance that started before it
    and still runs. One that ended during the reading is only in those taken
    before it. *)

type inventory_presence = Live | Retained

type inventory_instance = {
  instance_id : string; incarnation : string; run_id : string;
  package_id : string; title : string; package_revision : string;
  ui_category : Lane_addon_category.t option;
  (** The original worker package's navigation category, not the current
      declaration's category and never an execution decision. *)
  configuration : Lane_addon_retained_binding.configuration_owner option;
  presence : inventory_presence; phase : Lane_addon_types.phase;
}

val check_inventory_record : path:string -> Yojson.Safe.t -> (unit, string) result
(** The record decoder the operator's Inspect applies at [path]. Even a
    detached record that names its declaration must identify its file
    before it qualifies for the history exemption. Reads and writes nothing. *)

val live_instances : config:Workspace.config -> inventory_instance list
(** The instances this process holds, by instance id. Reads memory only: no
    retained record is read and nothing is reconciled. *)

val live_of_declaration :
  config:Workspace.config -> run_id:string -> installation_id:string -> string list
(** The ids of the {!live_instances} that one declaration runs in one world, in
    order. A cable names an add-on this way. *)

val exact_output_of_declaration :
  config:Workspace.config -> run_id:string -> installation_id:string -> output:string ->
  Lane_addon_types.exact_output option
(** The exact output [output] as the package of the declaration's live instance
    declares it: the declaration the host checks an answer against. [None] when
    none of the {!live_instances} of the declaration declares it. *)

val described_jobs : config:Workspace.config -> (Runtime_schema.addon_lane * string) list
(** What the installed add-ons say of the jobs they ask a model for
    ([[world.exact_outputs.<name>] description]). Reads the last reading of the
    declarations from memory, so there are none before the first one. *)

val asked_in : Lane_addon_config.declaration -> Runtime_schema.addon_lane list
(** Direct model jobs that this declaration can use. A patch-only output
    has no model table to fill in, and a disabled add-on asks for none. *)

val asked_jobs : config:Workspace.config -> Runtime_schema.addon_lane list
(** The direct jobs in {!asked_in} across the last reading of the
    declarations, whether runtime.toml has a table for them or not. *)

type inventory_issue = {
  issue_path : string;
  issue_owner : Lane_addon_retained_binding.retained_owner;
  issue_terminal : bool;
  issue_reason : Lane_addon_retained_binding.retained_fault_reason;
}

type inventory = {
  instances : inventory_instance list;
      (** What this process runs, and the saved records that are not detached. *)
  issues : inventory_issue list;
}

val read_retained_bindings :
  Lane_addon_instance.manager -> (Lane_addon_retained_binding.retained_reading, string) result

val read_retained_binding :
  Lane_addon_instance.manager -> instance_id:string ->
  (Lane_addon_retained_binding.retained_reading, string) result

val is_running : held -> Lane_addon_retained_binding.retained_binding -> bool

val without_live :
  held:held -> Lane_addon_retained_binding.retained_reading ->
  Lane_addon_retained_binding.retained_reading

val inventory_at_root : root:string -> inventory

val inventory_issue_message : inventory_issue -> string

val configuration_application :
  Lane_addon_instance.manager -> reader:Lane_addon_visibility.reader ->
  reading:Lane_addon_instance.configuration_reading -> inventory:inventory option ->
  Lane_addon_config.declaration -> Lane_addon_application.t

val persisted_binding :
  Lane_addon_instance.manager -> string ->
  (Lane_addon_retained_binding.retained_binding, Lane_addon_operation.error) result

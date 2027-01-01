(** Optional cross-lane observations. Domain meanings belong to packages;
    these types describe provenance, presentation and worker ownership only. *)
type contribution = Observe | Derive | Act
type row_kind = Event | Value | Relation
type evidence = { uri : string; sha256 : string option }
type clock = { domain : string; value : string }
type row = {
  id : string;
  lane_id : string;
  kind : row_kind;
  title : string;
  observed_at : float;
  subject_id : string;
  clock : clock option;
  actor : string option;
  fields : (string * Yojson.Safe.t) list;
  evidence : evidence list;
  related_ids : string list;
}
type coverage = {
  source_id : string;
  incarnation : string;
  cursor : string option;
  complete : bool;
  detail : string option;
}
type output = { rows : row list; coverage : coverage list }
type output_selection = All_lanes | Selected_lanes of string list
(** Package-local lane IDs, matched exactly after instance namespacing. *)
type output_ports = (string * output_selection) list
type runtime = Docker | Apple_container
val runtime_to_string : runtime -> string
val runtime_of_string : string -> runtime option
type resources = {
  cpus : float;
  memory_bytes : int64;
  pids : int option;
  (** Docker requires a PID limit. Apple microVMs omit it: their kernel is
      bounded by VM memory, not a Docker PID cgroup. *)
  max_reply_bytes : int;
  (** Declared once and read by several unrelated bounds: the size of a worker
      message the host accepts, the combined input the host acquires for the
      package, the namespaced observation the host retains, the model request
      and result it stores, and the record it reads back. A worker reply that
      fits may still be refused when host identity prefixes exceed the same
      observation envelope. *)
}

(** The one definition of a resource declaration the host can run. The manifest
    reader, the retained binding reader and the Docker worker all use it, so a
    declaration is refused where it is read rather than where it is installed.
    An Apple container declaration needs whole vCPUs, an exact number of MiB of
    at least 200 MiB (the least Apple [container] creates), and no [pids]. *)
val check_resources : ?runtime:runtime -> resources -> (unit, string) result
type container = {
  runtime : runtime;
  image : string;
  resources : resources;
}
(** Where a [host_process] package's worker executable, the first word of its
    command, is found. *)
type command_lookup =
  | As_written
      (** A word with a [/] is read from the package folder; a bare name is
          looked up on [PATH]. A manifest sets this. *)
  | Beside_masc
      (** Only a file of that name beside the MASC executable; [PATH] is not
          read. A declaration that names a package this server carries sets
          this ({!Lane_addon_config}), so the worker is the one installed with
          this server (RFC server-carries-its-machine-addon-packages 3.4). *)
type execution =
  | Container of container
  | Host_process of { max_reply_bytes : int; command_lookup : command_lookup }
type refresh_policy = Every_hint | Source_changes
type model_access = Model_disabled | Host_sampling
type state_storage = Ephemeral | Persistent
type tool_invocation = Direct | Host_context
type tool_callers =
  | Any_caller
      (** Any caller admitted by host permissions may discover and invoke the
          package's exported MCP tools (the default when [world.tools.callers]
          is omitted or ["any"]). *)
  | Keeper_only
      (** Only a verified Keeper principal may discover and invoke the
          package's exported MCP tools on the MCP surface
          ([world.tools.callers = "keeper"]). *)
  | Keeper_with_mac_apps
      (** Only a Keeper whose settings say [\[keeper.tools\] mac_apps = true]
          ([world.tools.callers = "keeper_with_mac_apps"]). *)
type replacement_check = {
  read_tool : string;
  scope_field : string;
  revision_field : string;
  checked_tools : string list;
}
(** An installation may offer one read after a worker change. Other named
    calls require a new decision carrying that worker's scope revision. *)
type tool_hook = Validate_input | Validate_output
(** A browser package's worker serves the one browser source its
    [browser_backend] names. *)
type worker_service = Mcp_tools | Browser_service of Browser_lane.Backend.t

type request_schema_policy = Package_schema_only | Consumer_request_schema
type exact_route = Lane_or_patch | Patch_only
(** An exact output normally takes its installation's lane and can ask
    the Patchbay when the lane has no table. [Patch_only] requires that
    absence. A conflicting lane never gets the input or supplies an answer. *)

type exact_output = {
  name : string;
  description : string option;
  schema : Yojson.Safe.t;
  request_schema : request_schema_policy;
  route : exact_route;
}
(** A named exact output the package asks the host to run: [[world.exact_outputs.<name>]]
    in the manifest, with the JSON Schema read from the package file it names.
    [description] is one line for the person who chooses its model, saying what
    the model does; no model reads it. The
    operator binds its slots per installation in [runtime.toml]. The package
    schema is always enforced. [Consumer_request_schema] additionally permits a
    request schema as the model requirement, with a partial required-shape check;
    the consumer owns complete validation of that schema before acting. *)

type host_request_listing =
  | One_answer
      (** [lane_host_requests] takes no argument and answers once with the
          requests the worker waits for (RFC operator-quiz §4.4). *)
  | Pages
      (** [[world] host_request_pages = true]: the worker answers one page per
          call. A page is [{"requests": [...]}] and lists, in rising
          request id order, the pending requests after the cursor it was asked
          with. The host asks for the next page after the last id of each page
          and stops at an empty page. Only the first page may also carry
          [preparing: true] to request another pass during maintenance. *)

type package = {
  id : string;
  revision : string;
  title : string;
  ui_category : Lane_addon_category.t option;
  (** Optional primary navigation category. No service, execution, permission or
      lifecycle decision may use this declaration. *)
  contributions : contribution list;
  execution : execution;
  worker_service : worker_service;
  command : string list;
  directory : string;
  action_tool : string option;
  state_storage : state_storage;
  tool_invocation : tool_invocation;
  tool_callers : tool_callers;
  replacement_check : replacement_check option;
  exported_tools : string list;
  (** Worker MCP tools explicitly published for this installation. Schemas come
      from the connected worker; a manifest alone does not make a tool callable. *)
  read_tools : string list;
  (** The exported tools the package file calls reads, in name order: a call
      changes nothing and carries nothing of the call outside the worker. It
      counts only for a package the operator's declaration installed
      ({!Lane_addon_tool_export.effect_kind}). *)
  tool_hooks : tool_hook list;
  (** Selected call middleware, in declaration order. Empty preserves the
      worker's native contract. These checks do not invoke a model. *)
  outputs : output_ports;
  refresh_policy : refresh_policy;
  model_access : model_access;
  binding_schema : Yojson.Safe.t option;
  presentation : Lane_addon_presentation.t;
  skills_directory : Skill_resource_path.t option;
  exact_outputs : exact_output list;
  (** Unique names in name order. A manifest contains all declared outputs;
      an installation contains only those selected by its [exact_outputs]
      override. Schema contents always come from the package. *)
  operator_asks : bool;
  (** [[world.asks] operator = true]: the package may ask the operator
      questions through its host requests (RFC operator-quiz §4.6). *)
  web_search : bool;
  (** [[world.web_search] = true]: the package may list secret-free
      web-search requests through its host requests; the host runs its
      existing provider chain and delivers the search envelope. *)
  shared_storage : bool;
  (** [[world] shared_storage = true] enables the storage request protocol
      on an operator installation. Folder access needs a separate grant. *)
  host_request_listing : host_request_listing;
  (** How the worker answers [lane_host_requests]. *)
}
val host_requests_tool : string
(** [lane_host_requests]: the worker lists the requests it waits for, in the
    package's {!host_request_listing}. *)
val operator_tool : string
(** Reserved private operator port. Cannot be an export or an action tool. *)

val host_result_tool : string
(** [lane_host_result]: the host delivers one final result. *)

val uses_host_requests : package -> bool
(** A package that declares an exact output, may ask the operator, or
    declares [world.web_search] or [world.shared_storage] waits on the host, so its worker must
    advertise both host request tools. *)

val exact_protocol : int
(** The Exact protocol this server speaks with a worker whose manifest
    declares exact outputs: the host request listing and result delivery, and
    the answers to Exact submit and status calls. Such a manifest names the
    protocol it was written for in [[world] exact_protocol], and
    {!Lane_addon_manifest.load} refuses any other value, so no server attaches
    a worker that speaks another protocol (RFC
    server-carries-its-exact-worker-packages 3.4). Raise it with any change to
    those messages. *)

val max_reply_bytes : package -> int
(** Transport/data envelope, independent of execution isolation. *)
val container : package -> (container, string) result
(** Refine a package at a container-only boundary; host processes have no image
    or container resource declaration. *)
val container_runtime : package -> runtime option
val state_directory_placeholder : string
(** The whole command argument that the host replaces with a [host_process]
    package's persistent state directory. A persistent [host_process] command
    carries exactly one, after the executable. No other command carries one. *)
val state_directory_arguments : string list -> int
(** How many arguments after the executable are {!state_directory_placeholder}. *)
val with_state_directory : directory:string -> string list -> string list
(** Replace every whole {!state_directory_placeholder} argument after the
    executable by [directory]. *)
val max_reply_bytes_placeholder : string
(** The whole command argument that the host replaces with the package's
    {!max_reply_bytes}, in either execution, so a worker can size its replies
    to the limit the host reads them under. The executable is never one. *)
val with_max_reply_bytes : package -> string list -> string list
(** Replace every whole {!max_reply_bytes_placeholder} argument after the
    executable by the package's {!max_reply_bytes}. *)
val validate_exported_tools : action_tool:string option -> string list -> (string list, string) result
(** Validate exact names, exclude worker control ports, and canonicalize order. *)

type phase = Attached | Observing | Failed of string | Detaching | Detached
val evidence_to_json : evidence -> Yojson.Safe.t
val evidence_of_json : Yojson.Safe.t -> (evidence, string) result
val row_to_json : row -> Yojson.Safe.t
val row_of_json : Yojson.Safe.t -> (row, string) result
val output_fields : output -> (string * Yojson.Safe.t) list
(** The members of {!output_to_json}'s object, for a caller that adds members of its own. *)
val output_to_json : output -> Yojson.Safe.t
val output_of_json : Yojson.Safe.t -> (output, string) result
val coverage_to_json : coverage -> Yojson.Safe.t
val phase_to_json : phase -> Yojson.Safe.t
val phase_of_json : Yojson.Safe.t -> (phase, string) result
val package_to_json : package -> Yojson.Safe.t
val execution_package_json : package -> Yojson.Safe.t
(** The package as a declaration revision reads it: every field except
    [ui_category], object keys sorted. *)
val execution_package_revision : package -> Agent_core_sha256.t
(** Preview identity, calculated from {!execution_package_json}. It covers
    the worker configuration even when a manifest author reuses a version. *)
val same_execution_package : package -> package -> bool
(** [Yojson.Safe.equal] on {!execution_package_json}. Two packages a declaration
    revision cannot tell apart are the same package. Callers retain their
    original owner, configuration and invocation checks; this is not admission. *)
val output_selection_to_json : output_selection -> Yojson.Safe.t
val output_selection_of_json : Yojson.Safe.t -> (output_selection,string) result
val select_output : instance_id:string -> output_selection -> output -> output
(** Select namespaced rows for a declared port. Coverage describes the whole producer. *)

val output_ports_to_json : output_ports -> Yojson.Safe.t
val selected_rows : instance_id:string -> output_selection -> row list -> row list
(** The rows of [instance_id]'s namespaced observation that an output port
    selects. *)
val observation_prefix : instance_id:string -> int -> string
(** What the host puts before a row id and each related id of the observation
    of that sequence. *)
val renumbered_rows : instance_id:string -> from:int -> seq:int -> row list -> row list
(** The namespaced rows of observation [from] as observation [seq] would name
    them, so that {!changed_outputs} can compare two stored observations. An id
    without the prefix of [from] stays as it is. *)
val changed_outputs :
  instance_id:string -> output_ports -> committed:row list -> next:row list -> string list
(** The output ports whose selected rows are not the same in [next] as in
    [committed]. Both are namespaced rows of [instance_id] under one
    observation sequence. Rows are the same when every field but
    [observed_at] is equal and they come in the same order: [observed_at] is
    when a row was looked at, and a package may stamp it on every observation
    of a world that did not change. *)

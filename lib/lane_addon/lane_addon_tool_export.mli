(** Frozen worker generation and schema. Values own no worker resources;
    invocation still revalidates the live connection, schema and caller access. *)
type owner
val create_owner : installation_id:string -> package_id:string -> instance_id:string -> owner
(** Fresh identity for one host worker start, shared by its created/ready
    connection wrappers. Equal instance strings do not make equal owners.
    [installation_id] is the id the worker is started with: its
    declaration's, or its instance's for one attached by hand. [package_id]
    is the package it runs, which names no read until {!naming_reads}. *)
val naming_reads : owner -> operator_owned:bool -> read_tools:string list -> owner
(** The same owner with the [read_tools] of its package file. [operator_owned]
    is {!Lane_addon_operator_authority.operator_owned} of the running entry. *)
val with_tool_callers : owner -> Lane_addon_types.tool_callers -> owner
(** The same owner with the [world.tools.callers] policy of its package file. *)
val installation_id : owner -> string
val package_id : owner -> string
val equal_owner : owner -> owner -> bool
val configured_owner :
  owner:owner -> observation_effect:(string -> Lane_addon_call_context.observation_effect) ->
  installation_id:string -> run_id:string ->
  source_path:string -> package:Lane_addon_types.package -> binding:Yojson.Safe.t ->
  owner
(** Enrol a shared operator installation only after a successful private
    read-only handshake. Retains the owner's generation and no callback. *)
val replacement_check : owner -> Lane_addon_types.replacement_check option
val belongs_to : owner -> run_id:string -> installation_id:string -> package_id:string -> bool
(** A host-configured shared worker enrolled by the read handshake,
    matching the installation and run that supplied an incoming event. *)

val same_installation : owner -> owner -> bool
(** Only two enrolled workers of the same installation, run, package, source,
    binding, hooks, named reads and replacement contract may start a fresh
    status read. *)

type t = private
  { owner : owner; instance_id : string; tool : Mcp_protocol.Mcp_types.tool }
val create : owner:owner -> tool:Mcp_protocol.Mcp_types.tool -> t
(** Reuse the same export under the exact owner and Tool objects. Weak keys
    retain it only while those inputs are owned; no temporary wrapper identity,
    schema/name equality or cached execution result grants reuse. *)
val effect_kind : t -> Outside_text_laws.effect_kind
(** {!Outside_text_laws.addon_effect}: [Within] for a tool that the package of
    an operator's installation names in [read_tools], else [Writes_outside].
    The worker's MCP hints and its [lane_tool_effects] answer are not read. *)
val tool_callers : t -> Lane_addon_types.tool_callers
(** The [world.tools.callers] policy declared by the owning package. *)
val is_always_reviewed : t -> bool
(** Whether each call waits for an approval, whatever the rules of the Keeper
    say: the tool does something in the apps of the Mac. *)
val permits_principal : Lane_addon_call_context.principal -> Lane_addon_types.tool_callers -> bool
(** Whether a caller of this kind may discover and invoke tools under
    [tool_callers]. Which Keepers may use Mac apps is asked where the
    installations are read ({!Lane_addon_instance.offers}). *)

type conflict_reason = Reserved_host_name | Multiple_installations
type conflict = { name : string; instances : string list; reason : conflict_reason }
type snapshot = { exports : t list; conflicts : conflict list }
val isolate : reserved:string list -> t list -> snapshot
(** Omit every export of a conflicting name, retaining unrelated exports and
    typed diagnostics. A reserved host descriptor is never removed. *)
val isolate_name : reserved:string list -> name:string -> t list -> t list
(** The exports that {!isolate} keeps under [name]: the only one there is, or
    none when the name is reserved or exported more than once. *)
type webhook_route =
  { webhook_run : string
  ; webhook_installation : string
  ; webhook_package : string
  }
val for_webhook : webhook_route -> reserved:string list -> t list -> snapshot
(** Host-only lookup for a retained, installation-addressed delivery.
    Keep reserved names and ambiguous names within its origin quarantined. *)
type webhook_availability = Serving of snapshot | Unavailable | Replaced
val webhook_availability : webhook_route -> reserved:string list -> t list -> webhook_availability
(** Classify one ready inventory. The original run takes precedence even when
    its exports are quarantined. A replacement matches installation and package. *)
val conflict_to_string : conflict -> string

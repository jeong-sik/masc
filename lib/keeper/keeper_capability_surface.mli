(** Immutable Tool and Skill authority for one Keeper turn.

    The caller supplies an already-frozen global catalog.
    This module applies the Keeper's [tool_deny] and Skill-name selections
    once; Tools and Skills must consume this value instead of reopening either
    catalog. *)

type t

type capability_availability =
  | Active
  | Outside_skill_surface
  | Not_model_invocable
  | Denied_by_profile
      (** A model-visible Tool the Keeper profile's [tool_deny] names. It is
          not in {!descriptors}; the row says why. *)
  | Github_reader_not_ready of Repository_pulls.reader
      (** [keeper_pull_requests_list] while the server's own GitHub reader
          cannot read. It is not in {!descriptors}, and the reader says what is
          missing. Never [Reader_ready]. *)
  | Invalid_definition
  | Missing_configured_skill

type skill_exposure =
  | Model_visible
  | Operator_only
(** Exposure is derived for this Keeper turn after exact name selection.
    It is not the global catalog's [Effective | Shadowed] status. *)

type tool_capability = private
  { descriptor : Keeper_tool_descriptor.t
  ; availability : capability_availability
  }

type ordinary_tool_reference = private
  { descriptor_id : string
  ; capability_id : string
  }
(** Exact identity of one ordinary Tool. It carries no display name or alias
    and can only be constructed from a capability in a frozen surface. *)

type skill_identity =
  | Exact_skill of Keeper_skill_inventory.skill_inventory_item
  | Missing_configured_skill_name of string

type skill_capability = private
  { identity : skill_identity
  ; exposure : skill_exposure
  ; availability : capability_availability
  }

type candidate =
  | Ordinary_tool of tool_capability
  | Attached_tool of Agent_core.Types.tool_schema
  | Skill of skill_capability

val with_attached_tools : t -> Agent_core.Types.tool_schema list -> t
(** Bind discovery to the attached service schemas kept for this turn, after
    profile selection. The resulting inventory and search share their names
    and digest. No descriptors, dispatch permissions or loaded tools change.
    A restricted MASC surface never advertises attached services. *)

val create
  :  tool_deny:string list
  -> skill_names:string list option
  -> global_skill_catalog:Keeper_skill_catalog.t
  -> skill_inventory:Keeper_skill_inventory.t
  -> t

val create_with_policy
  :  masc_tools:Keeper_masc_tools.t
  -> tool_deny:string list
  -> skill_names:string list option
  -> global_skill_catalog:Keeper_skill_catalog.t
  -> skill_inventory:Keeper_skill_inventory.t
  -> t
(** [tool_deny] holds model-visible tool names (e.g.
    ["keeper_fork"; "masc_keeper_delegate"]) the keeper's profile
    refuses; matching descriptors are neither listed to the model nor present
    in the dispatch bundle built from {!descriptors}, and their inventory row
    reads [Denied_by_profile]. Denying [keeper_task_create] also excludes
    [masc_batch_add_tasks], which can create a single task. Denying only the
    batch tool leaves single creation available.
    A name that matches no model-visible descriptor
    is refused where the profile loads. A keeper with no selection passes
    [[]]: the argument is mandatory because an optional here would sit in
    front of only labelled arguments, which OCaml never erases. *)

val create_with_descriptors
  :  tool_descriptors:Keeper_tool_descriptor.t list
  -> tool_deny:string list
  -> skill_names:string list option
  -> global_skill_catalog:Keeper_skill_catalog.t
  -> skill_inventory:Keeper_skill_inventory.t
  -> t

val create_with_descriptors_policy
  :  masc_tools:Keeper_masc_tools.t
  -> pull_requests_reader:Repository_pulls.reader option
  -> tool_descriptors:Keeper_tool_descriptor.t list
  -> tool_allow:string list option
  -> tool_deny:string list
  -> withheld_skill_sources:string list
  -> skill_names:string list option
  -> global_skill_catalog:Keeper_skill_catalog.t
  -> skill_inventory:Keeper_skill_inventory.t
  -> t
(** Use the same frozen descriptor objects that projected the Skill catalog
    and inventory. Profile allowlist and denial are applied here: when
    [tool_allow] is [Some names], only matching model-visible descriptors are
    admitted (and [Some []] admits none while keeping attached services active
    under [Keeper_masc_tools.Full]); [tool_deny] narrows that selection.

    A Skill from one of [withheld_skill_sources]
    ({!Keeper_turn_tool_authority.t}) is not offered, and its row reads
    [Denied_by_profile].

    [pull_requests_reader] is the server's GitHub reader as a refresh resolved
    it ({!Repository_pulls.resolved_reader}). While it cannot read,
    [keeper_pull_requests_list] is left off the turn. [None], before the first
    refresh, leaves the tool where it is: a restart must not take it away and
    bring it back once the first refresh returns. *)

val masc_tools : t -> Keeper_masc_tools.t
(** The set this surface was frozen with. Under [Board_reads] every other
    tool's row reads [Denied_by_profile] and no Skill is offered. *)

val find_descriptor_by_id : t -> string -> Keeper_tool_descriptor.t option
val find_descriptor_by_name : t -> string -> Keeper_tool_descriptor.t option
(** Lookups return only exact descriptors admitted by this frozen surface. *)

val find_addon_export : t -> string -> Lane_addon_tool_export.t option
(** The export of that name which a call on this surface may reach, by itself
    or through the machines' tools. *)

val descriptors : t -> Keeper_tool_descriptor.t list

val admits : t -> Keeper_tool_descriptor.t -> bool
(** Whether this exact descriptor value is on the surface. Dispatch
    decides with this predicate. *)

val tool_row_availability :
  t -> Keeper_tool_descriptor.t -> capability_availability option
(** The inventory row for this exact descriptor value, or [None] when no row
    holds it. *)

val tool_row_availability_for_name : t -> string -> capability_availability option
(** The inventory row whose descriptor answers to this model name, or [None]
    when no row does. A dispatch rejection reports this instead of a bare
    "outside the surface" when a row exists. *)

val skill_row_for_name : t -> string -> skill_capability option
(** The inventory row for the Skill this name selects, or [None] when neither
    the catalog nor the profile names a Skill of that name. A [keeper_skill]
    rejection reports the row's availability instead of a bare "no Skill is
    named" when a row exists. *)

val skill_projection : t -> Keeper_skill_catalog.turn_projection
val skill_catalog : t -> Keeper_skill_catalog.t

(** The catalog Skills this keeper's [skills] names selection leaves out of
    its Skill list. [keeper_skill] still reads one by its exact name. *)
val skill_outside_selection : t -> Keeper_skill_catalog.t
val tool_capabilities : t -> tool_capability list

val skill_capabilities : t -> skill_capability list
(** Exact inventory rows plus configured names that have no matching valid or
    invalid catalog item. An invalid configured Skill is reported once as
    [Invalid_definition], never again as [Missing_configured_skill]. *)
val skill_snapshot_revision : t -> Skill_catalog_snapshot.snapshot_revision
val skill_available_list : t -> Skill_source_config.available_list option
(** The turn's discovery mode. A profile without capability search falls
    back from [Deferred] to [Names] for its selected Skills. [None] when
    the frozen snapshot has no accepted [[skills]] table. *)
val candidates : t -> candidate list
val digest_material_to_yojson : t -> Yojson.Safe.t
(** Private canonical digest projection exposed for focused verification.
    Tool rows bind the exact input schema. Skill rows bind logical source
    identity and exact content revision while excluding resolved host paths,
    OS error detail, and the path-dependent snapshot revision. Public
    diagnostic projections remain unchanged. *)
val digest : t -> string
(** SHA-256 of the ordered, typed Tool and Skill capability projection. The
    separately exposed Skill snapshot revision is not digest material. *)

val inventory_to_yojson : t -> Yojson.Safe.t
(** The complete v2 inventory for [keeper_tools_list]. Each [tools] availability
    has [names] and, when needed, [details] for named transport aliases and
    reader states. Attached names are active even when schema loading is
    deferred. Each [skills] availability groups names by kind (instruction,
    invalid, missing_configured). Groups retain duplicate names in input order.
    {!candidate_to_yojson} gives the invocation name and description for
    a search match without exposing the attached service's input schema. *)

val capability_availability_to_string : capability_availability -> string

val availability_detail_fields : capability_availability -> (string * Yojson.Safe.t) list
(** The fields an availability carries beyond its name: [github_reader], the
    reader's state, for [Github_reader_not_ready], none for the rest. The
    model-facing rows append these: [keeper_tools_list], capability search, and
    a frozen-surface dispatch rejection. A Tool's row in the digest material
    carries them too; a Skill's row there has the availability name only. *)
val skill_capability_to_yojson : skill_capability -> Yojson.Safe.t
val candidate_to_yojson : candidate -> Yojson.Safe.t
val candidate_name : candidate -> string
val candidate_description : candidate -> string
val candidate_invocation_name : candidate -> string option

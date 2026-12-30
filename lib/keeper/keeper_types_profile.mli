(** Keeper config and prompt loading. *)

include module type of Keeper_config
include module type of Keeper_types_profile_sandbox
  with type sandbox_profile = Keeper_types_profile_sandbox.sandbox_profile
   and type network_mode = Keeper_types_profile_sandbox.network_mode

type 'a context =
  { config : Workspace.config
  ; agent_name : string
  ; sw : Eio.Switch.t
  ; clock : 'a Eio.Time.clock
  ; proc_mgr : Eio_unix.Process.mgr_ty Eio.Resource.t option
  ; net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t option
  ; publication_recovery_provider :
      Keeper_publication_recovery_availability.provider
  }

type tool_result = Tool_result.result

val tool_result_ok : ?tool_name:string -> string -> tool_result
val tool_result_ok_data : ?tool_name:string -> Yojson.Safe.t -> tool_result
(** [class_] is required on purpose. It defaulted to [Runtime_failure] until
    2026-08-26, so 80 of 83 call sites labelled every refusal a crash without
    deciding: argument validation, not-found, and genuine faults all arrived
    the same. [Tool_bridge] lowers a fault to [Unknown] instead of
    [Deterministic], so an agent retried calls that could never succeed. The
    layer below ([Tool_result.error]) already requires the class; a default
    here took that back. *)
val tool_result_error :
  ?tool_name:string -> class_:Tool_result.tool_failure_class -> string -> tool_result
val tool_result_error_data :
  ?tool_name:string ->
  ?effect_disposition:Tool_result.failure_effect_disposition ->
  class_:Tool_result.tool_failure_class ->
  Yojson.Safe.t ->
  tool_result

val tool_result_with_tool_name : tool_name:string -> tool_result -> tool_result
val tool_result_body : tool_result -> string
val tool_result_success : tool_result -> bool

val short_preview : ?max_len:int -> string -> string
val ensure_dir : string -> string
val dedupe_keep_order : 'a list -> 'a list
val normalize_name_list : string list -> string list
include module type of Keeper_types_profile_defaults

val keeper_profile_defaults_materializable_for_name :
  base_path:string -> string -> bool

val profile_defaults_of_toml :
  Keeper_toml_loader.toml_doc -> (keeper_profile_defaults, string) result

val validate_keeper_instructions : string option -> (unit, string) result
(** Creation and boot require the same instructions. The text itself, including
    line breaks and indentation, stays as the operator wrote it. *)

type keeper_toml_error_kind =
  Keeper_types_profile_toml.keeper_toml_error_kind =
  | Read_error
  | Parse_error
  | Profile_error of Keeper_toml_key.t option
  | Invalid_name
  | Invalid_file_name
  | Declaration_not_found of string
  | Unknown_allow_tool of string list
  | Unknown_deny_tool of string list

type keeper_toml_load_error =
  Keeper_types_profile_toml.keeper_toml_load_error =
  { keeper_path : string
  ; failing_path : string
  ; kind : keeper_toml_error_kind
  ; detail : string
  }

val keeper_toml_load_error_to_string : keeper_toml_load_error -> string

val unknown_allow_tools : string list option -> string list
(** The subset of a [keeper.tools.allow] list that names no model-visible
    descriptor. Every load path refuses a profile for which this is
    non-empty, so a reader past the load may only assert on it. *)

val unknown_deny_tools : string list -> string list
(** The subset of a [keeper.tools.deny] list that names no model-visible
    descriptor. Every load path refuses a profile for which this is
    non-empty, so a reader past the load may only assert on it. *)

val load_keeper_toml :
  string -> (string * keeper_profile_defaults, keeper_toml_load_error) result

type keeper_toml_discovery =
  Keeper_types_profile_toml.keeper_toml_discovery =
  | Loaded of
      { keeper_name : Keeper_id.Keeper_name.t
      ; defaults : keeper_profile_defaults
      }
  | Invalid of
      { keeper_name : Keeper_id.Keeper_name.t
      ; error : keeper_toml_load_error
      }
  | Not_a_keeper of { error : keeper_toml_load_error }

val keeper_toml_discovery_name : keeper_toml_discovery -> Keeper_id.Keeper_name.t option
val discover_keepers_toml : string -> keeper_toml_discovery list
val keeper_toml_path_opt_for_base_path :
  base_path:string -> string -> string option
val load_keeper_profile_defaults_result_for_base_path :
  base_path:string ->
  string ->
  (keeper_profile_defaults, keeper_toml_load_error) result
(** A keeper with no [keepers/<name>.toml] is [Error] with kind
    [Declaration_not_found name] and the expected path as [failing_path];
    it never loads as empty defaults. A file whose [keeper.name] differs
    from [<name>] is refused with kind [Invalid_name], matching
    {!snapshot_profile_defaults}. *)

type keeper_declaration =
  { declared_group : string option
  ; profile_defaults : (keeper_profile_defaults, keeper_toml_load_error) result
  }
(** A parsed and named declaration has a group even when its instructions
    are missing or invalid. [profile_defaults] still refuses materialization. *)

val load_keeper_declaration_for_base_path :
  ?existing_file:(string -> bool) ->
  ?list_dir:(string -> (string list, string) result) ->
  base_path:string -> string -> (keeper_declaration, keeper_toml_load_error) result
(** The file must have an exact directory entry. [list_dir] is asked for the
    directory only when this file has changed since the last answer. The
    optional filesystem operations allow tests to model case-insensitive lookup
    and read errors. *)

(** One projection's immutable declaration reads. Capture a new snapshot for
    each projection so edits, additions, removals, and parse/instruction errors
    are observed without a freshness interval. A capture lists the keepers
    directory and reads each file named as a Keeper once; it does not open the
    others, which declare no Keeper. When the ordered paths and exact
    bytes equal the previous capture's for the same base path and keepers
    directory, that capture is returned without parsing. Otherwise the captured
    bytes are inspected without reopening the files. Successful per-file parses
    can be reused for the same path and complete captured content. Read failures
    are returned but not held; errors determined by readable bytes are held. Same-size edits,
    replacements with preserved mtime, and newly unreadable files are observed
    on the next capture. The files are read individually, so a capture is not
    an atomic transaction across the directory. In-process writers can still
    drop every held capture with {!invalidate_keeper_profile_snapshots}.
    A declaration is indexed by its file name and, when [keeper.name] differs,
    by that name too, refused under both. *)
type keeper_profile_snapshot
val read_keeper_profile_snapshot : base_path:string -> keeper_profile_snapshot

val read_available_keeper_profile_snapshot :
  base_path:string -> (keeper_profile_snapshot, string) result
(** [Error] says why the keepers directory gave no list: it is missing, is not
    a directory, or cannot be read. An existing empty directory yields a
    snapshot with no members. The snapshot uses the same single listing. *)

module For_testing : sig
  val read_keeper_profile_snapshot :
    after_read:(string -> unit) -> base_path:string -> keeper_profile_snapshot
end

val snapshot_configured_keeper_names : keeper_profile_snapshot -> Keeper_id.Keeper_name.t list
val snapshot_declarations :
  keeper_profile_snapshot -> (string * (keeper_declaration, keeper_toml_load_error) result) list
(** Each indexed identity once, including both refused names when a
    file disagrees with its declaration. Use the configured names to
    display the roster. Use this index to check an earlier identity. *)

val snapshot_invalid_file_names : keeper_profile_snapshot -> string list
(** Basenames without an extension, retained for checks that must account for omitted files. *)

val snapshot_has_file : keeper_profile_snapshot -> string -> bool
(** Whether this identity has a file of its own in the same listing.
    Two refused names for one mismatched file can yield only one seat. *)

val snapshot_keeper_declaration :
  keeper_profile_snapshot -> string -> (keeper_declaration, keeper_toml_load_error) result
val snapshot_profile_defaults :
  keeper_profile_snapshot -> string ->
  (keeper_profile_defaults, keeper_toml_load_error) result
(** A name the snapshot holds no declaration for is [Error] with kind
    [Declaration_not_found name]. *)

(** Keepers grouped by normalized declared group name.
    [group_name = None] represents ungrouped keepers and sorts after all
    [Some _] groups. *)
type keeper_group =
  { group_name : string option
  ; keepers : string list
  }

(** Group [(keeper_name, declared_group)] pairs using [normalize_keeper_group],
    ordering named groups with [String.compare], placing ungrouped ([None])
    last, and sorting each bucket's [keepers] with [String.compare] while
    preserving duplicate names. *)
val group_keepers : (string * string option) list -> keeper_group list

(** Group the successfully declared keepers among the given names from a
    captured snapshot, skipping names whose declaration is [Error _]. *)
val snapshot_keeper_groups :
  keeper_profile_snapshot -> string list -> keeper_group list

type declarative_manifest_snapshot =
  | Declarative_manifest_missing
  | Declarative_manifest_present of
      { path : string
      ; sha256 : string
      }

type declarative_materialization_defaults =
  { profile_defaults : keeper_profile_defaults
  ; manifest_snapshot : declarative_manifest_snapshot
  }

(** What [bytes] declare as the file at [path], judged as every load judges
    it: the keys, their types, the Keeper's name and that it is the file's
    name. The instructions are not judged. *)
val declared_profile_of_content :
  path:string -> string -> (keeper_profile_defaults, keeper_toml_load_error) result

(** Validate the complete materialization contract from already captured bytes,
    without re-reading the manifest or mutating workspace state. *)
val materialization_defaults_of_content :
  path:string -> string -> (keeper_profile_defaults, keeper_toml_load_error) result

type materialization_assessment =
  { provisional : declarative_materialization_defaults
  ; finish_repair :
      (string * Keeper_toml_loader.toml_edit) list ->
      (declarative_materialization_defaults, keeper_toml_load_error) result
  }

(** Read the manifest once. [provisional] supplies the defaults for policy
    checks. When the original needs repair and policy changes the edits,
    [finish_repair] applies the complete final edits to the same original
    bytes and strictly validates the result. An unchanged repair, a healthy
    file, or a missing file reuses the first assessment. The snapshot always
    identifies the original disk state. *)
val assess_declarative_materialization :
  base_path:string -> name:string ->
  toml_edits:(string * Keeper_toml_loader.toml_edit) list ->
  (materialization_assessment, keeper_toml_load_error) result

(** The materialization defaults of the declared Keeper. A file the strict
    load refuses is repaired before it is reported: the call's field edits
    are applied to the current bytes and the merged content is validated
    with the same strict reader. A merged file that validates proceeds with
    its defaults; one that does not is refused with the merged error, which
    names a defect in the proposed end state rather than a stale defect the
    patch already repairs. When no merged content can be formed (unreadable
    or uneditable file), the original load error stands. The snapshot always
    hashes the bytes on disk. *)
val load_declarative_materialization_defaults_or_merged :
  base_path:string -> name:string ->
  toml_edits:(string * Keeper_toml_loader.toml_edit) list ->
  (declarative_materialization_defaults, keeper_toml_load_error) result

val invalidate_keeper_profile_snapshots : unit -> unit
(** Drops every held directory snapshot. Per-file parses remain eligible for
    exact-byte reuse; each capture still lists and rereads every declaration.
    Then announces the roster, since a declaration names its Keeper's group,
    and calls the observer {!install_snapshots_invalidated_observer} set. *)

val install_snapshots_invalidated_observer : (unit -> unit) -> unit
(** Set what runs after each {!invalidate_keeper_profile_snapshots}, on the
    caller's fiber and possibly under the caller's file lock. The observer
    must not yield or raise. It hears only the writes that call
    {!invalidate_keeper_profile_snapshots}; a write that skips the call, such
    as a prompt preset restoring instructions, is not heard. A later install
    replaces the earlier one. *)

type keeper_toml_config_error =
  { keeper_name : string
  ; keeper_path : string
  ; failing_path : string
  ; kind : keeper_toml_error_kind
  ; detail : string
  }

type keeper_config_probe_error_kind =
  | Directory_resolution_error
  | Not_a_directory
  | Directory_read_error

type keeper_config_probe_error =
  { directory_path : string option
  ; kind : keeper_config_probe_error_kind
  ; detail : string
  }

val keeper_toml_config_error_to_json : keeper_toml_config_error -> Yojson.Safe.t
val keeper_config_probe_error_to_json : keeper_config_probe_error -> Yojson.Safe.t
val keeper_toml_config_error_of_load_error :
  keeper_name:string -> keeper_toml_load_error -> keeper_toml_config_error
val keeper_toml_config_errors_in_dir_result :
  string -> (keeper_toml_config_error list, keeper_config_probe_error) result
val keeper_toml_config_errors_result :
  unit -> (keeper_toml_config_error list, keeper_config_probe_error) result

type keeper_default_source_snapshot =
  { source_kind : string option
  ; defaults : keeper_profile_defaults
  ; config_error : keeper_toml_load_error option
  }

val keeper_default_source_snapshot :
  base_path:string -> string -> keeper_default_source_snapshot
val keeper_dir : Workspace.config -> string
val keeper_meta_path : Workspace.config -> string -> string
val session_base_dir : Workspace.config -> string

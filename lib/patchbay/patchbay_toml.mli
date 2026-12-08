(** Strict TOML 1.0 parser, canonical renderer, and 2-tier authority checks
    for server-owned patch files under [<config_root>/patches/<id>.toml]
    ([RFC-a-patch-cable-connects-named-jacks-across-modules] §7). *)

type lane_archetype =
  | Archetype_goal
  | Archetype_pipeline
  | Archetype_watch
  | Archetype_solo

val parse_lane_archetype : string -> (lane_archetype, string) result
val lane_archetype_to_string : lane_archetype -> string

type patch_doc = {
  id : string;
  name : string;
  description : string;
  enabled : bool;
  operator_authority : bool;
  archetype : lane_archetype option;
  cover : string option;
  utilities : (string * Patchbay_signal.utility_spec) list;
  cables : Patchbay_signal.cable list;
  inserts : Patchbay_signal.insert_binding list;
}

val validate_patch_id : string -> (string, string) result
(** Validate a lowercase ASCII slug matching [[a-z0-9]+(-[a-z0-9]+)*] up to 64
    characters. *)

val parse_out_jack : string -> (Patchbay_signal.out_jack, string) result
val out_jack_to_string : Patchbay_signal.out_jack -> string

val parse_in_jack : string -> (Patchbay_signal.in_jack, string) result
val in_jack_to_string : Patchbay_signal.in_jack -> string

val parse_filter : string -> (Patchbay_signal.cable_filter, string) result
val filter_to_string : Patchbay_signal.cable_filter -> string

val parse_gate : string -> (Patchbay_signal.gate_condition, string) result
val gate_to_string : Patchbay_signal.gate_condition -> string

type parse_error =
  | Invalid_toml of string
  | Invalid_schema of string
  | Invalid_graph of Patchbay_signal.validation_error list

val parse_error_to_string : parse_error -> string

val has_addon_act_cable : patch_doc -> bool
(** Return [true] when any cable in [doc.cables] targets
    [Patchbay_signal.In_addon_act _]. *)

val parse_toml : id:string -> string -> (patch_doc, parse_error) result
(** Strictly parse a patch TOML document via [Otoml_strings.parse], enforcing:
    - only [[patch]], [[[utilities]]], [[[cables]]], and [[[inserts]]] top-level keys;
    - no unknown keys inside any table and no embedded [id] in [[patch]];
    - [[[inserts]]] non-empty or any [in.act:<action_id>] cable requires
      [operator_authority = true];
    - static graph validity via {!Patchbay_signal.validate_graph}. *)

val to_toml_string : patch_doc -> string
(** Render a canonical TOML 1.0 document that round-trips through
    {!parse_toml}. *)

type caller =
  | Operator
  | Keeper of string

type auth_error =
  | Operator_authority_required of string
  | Protected_patch_immutable_by_keeper of string

val auth_error_to_string : auth_error -> string

val authorize_write :
  caller:caller ->
  existing:patch_doc option ->
  candidate:patch_doc ->
  (unit, auth_error) result
(** Enforce 2-tier authority:
    - [Keeper _] cannot modify a patch whose [existing] version has
      [operator_authority = true], non-empty [inserts], or any
      [in.act:<action_id>] cable;
    - [Keeper _] cannot set [operator_authority = true], include any
      [[[inserts]]] bindings, or wire any [in.act:<action_id>] cable;
    - any caller (including [Operator]) must set [operator_authority = true]
      when [candidate.inserts <> []] or {!has_addon_act_cable} [candidate]. *)

val authorize_delete :
  caller:caller ->
  existing:patch_doc ->
  (unit, auth_error) result
(** Refuse [Keeper _] deletion when [existing.operator_authority] is [true],
    [existing.inserts <> []], or {!has_addon_act_cable} [existing]. *)

val patches_dir : config_root:string -> string
val patch_file_path : config_root:string -> id:string -> string

type refused_reason =
  | Refused_dir_error
  | Refused_invalid_filename
  | Refused_io_error
  | Refused_invalid_toml
  | Refused_invalid_schema
  | Refused_invalid_graph

val refused_reason_to_string : refused_reason -> string

type refused_patch = {
  id_or_file : string;
  reason : refused_reason;
  detail : string;
}

type scan_result = {
  active_patches : patch_doc list;
  refused_patches : refused_patch list;
}

val scan_dir : config_root:string -> scan_result
(** Scan [<config_root>/patches] deterministically for [.toml] files, enforcing
    regular-file reads, strict slug filenames, {!parse_toml}, and cross-patch
    turnless cycle detection via {!Patchbay_signal.validate_patch_union} over
    all parsed [enabled] patches. Because each patch ID is derived from a unique
    [<id>.toml] filename stem in [Sys.readdir], every entry passed to
    {!Patchbay_signal.validate_patch_union} carries a distinct [patch_id]. A
    missing directory yields empty lists. Any
    [enabled] patch participating in a cyclic turnless SCC is quarantined into
    [refused_patches] with [Refused_invalid_graph] naming conflicting peer patch
    IDs and witness path; unaffected and disabled patches stay in
    [active_patches]. *)

val save_atomic :
  config_root:string ->
  caller:caller ->
  existing:patch_doc option ->
  patch_doc ->
  (unit, string) result
(** Validate patch id, 2-tier authority, static graph, canonical TOML round-trip
    via {!parse_toml}, and — when [doc.enabled = true] — absence of cross-patch
    turnless cycles against active enabled peer patches via {!scan_dir} and
    {!Patchbay_signal.validate_patch_union} (excluding any existing peer with
    the same [id] so every entry carries a distinct [patch_id]) before creating
    directories or
    writing atomically via [Fs_compat.save_file_atomic]. When
    [doc.enabled = false], union-graph cycle validation is skipped so callers
    can disable a patch to break an offline cycle. *)

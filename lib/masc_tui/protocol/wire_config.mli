(** Settings codecs combining [/api/v1/tui/preferences],
    [/api/v1/config/schema?target=...], and [/api/v1/config/patch].

    Enforces secret redaction on schema decode (raw secret strings are rejected)
    and typed CAS patching ([expected_sha256], [dry_run], unified diff preview,
    [diff_hunks], [snapshot_id], [reload_scope]). *)

open Masc_tui_core

type config_target =
  | Target_runtime
  | Target_keeper of string
  | Target_keeper_create

val tui_preferences_path : string
val tui_preferences_read_path : string
val config_schema_path : config_target -> string
val config_patch_path : string

(** {1 TUI Preferences ([/api/v1/tui/preferences])} *)

type tui_preferences = {
  theme : string option;
  language : Say.lang option;
  board_sort : string option;
  reduce_motion : bool option;
  hints_visible : bool option;
  coalesce_queued_input : bool option;
  send_on_stop : bool option;
  audio_input_device : string option;
  pele_timeout_s : float option;
}

val default_pele_timeout_s : float
(** Explicit Memory diagrams have no elapsed-time deadline by default. *)

type tui_preference_change =
  | Pref_theme of string option
  | Pref_language of Say.lang
  | Pref_board_sort of string

val decode_tui_preferences : Yojson.Safe.t -> (tui_preferences, string) result
val encode_tui_preference_change : tui_preference_change -> Yojson.Safe.t

type tui_preference_receipt =
  | Preference_committed of Runtime_commit_wire.Commit.t
  | Preference_unchanged of {
      revision : Runtime_commit_wire.config_source_revision;
      warnings : Runtime_commit_wire.config_lock_warning list;
    }

val decode_tui_preference_receipt :
  tui_preference_change -> Yojson.Safe.t -> (tui_preference_receipt, string) result
(** The receipt must identify the submitted field and value. An unchanged
    file has an observed revision and no new commit. *)

(** {1 Config Schema ([/api/v1/config/schema])} *)

(** The Settings tab a field is changed in. *)
type config_category =
  | Cat_general_ui
  | Cat_keepers_companies
  | Cat_sandbox_ssh
  | Cat_voice_integrations
  | Cat_board_memory_candle

val category_of_settings_tab : Nav.settings_tab -> config_category
val settings_tab_of_category : config_category -> Nav.settings_tab
val config_category_to_string : config_category -> string

type provenance = Shared_types.Config_provenance.t =
  | Prov_default
  | Prov_global
  | Prov_project
  | Prov_keeper
  | Prov_env_override

type value_state = Shared_types.Config_value_state.t =
  | Optional_unset
  | Inherited
  | Written_as_shipped
  | Written_unlike_shipped
  | Written_unshipped

type reload_scope = Shared_types.Config_reload_scope.t =
  | Hot_reload
  | Next_turn
  | Restart_required

type secret_source =
  | Secret_env of string
  | Secret_inline_redacted
  | Secret_unset

(** One end of a float range: the value may sit on it, or must stay
    strictly inside it. *)
type float_bound = Shared_types.Config_field_kind.bound =
  | Inclusive of float
  | Exclusive of float

type field_kind =
  | Field_bool
  | Field_int of { min : int option; max : int option }
  | Field_float of { lower : float_bound option; upper : float_bound option }
  | Field_string  (** One line of text. A line break is not part of the value. *)
  | Field_text  (** Text of any number of lines. Line breaks are part of the value. *)
  | Field_enum of string list
  | Field_network_mode of { options : string list; policy_backends : string list }
      (** The Keeper's network modes and the backends that offer its proxy. *)
  | Field_string_list
  | Field_structured
  | Field_secret

type field_value =
  | Val_bool of bool
  | Val_int of int
  | Val_float of float
  | Val_string of string
  | Val_string_list of string list
  | Val_structured of Yojson.Safe.t
  | Val_secret of { configured : bool; source : secret_source }
  | Val_null

type schema_field = {
  table : string;
  key : string;
  full_key : string;
  label : string;
  env : string option;
  description : string option;
  kind : field_kind;
  value : field_value;
  default_value : field_value option;
  provenance : provenance;
  value_state : value_state;
  shipped_value : field_value option;
  reload_scope : reload_scope;
  secret : bool;
  writable : bool;
}

val value_fits_kind : kind:field_kind -> field_value -> bool
(** Whether [kind] can hold the value. A schema row whose file holds one it
    cannot hold keeps that value as written, and this answers [false] for it.
    [Val_null], a key nobody wrote, fits every kind. A secret row always
    answers [true]: decoding refuses anything there but its state. *)

type schema_section = {
  id : string;
  category : config_category;
  title : string;
  fields : schema_field list;
}

type config_schema = {
  target : config_target;
  keeper : string option;
  file_exists : bool;
  file_sha256 : string;
  sections : schema_section list;
}

(** What a runtime field belongs to, as the server's [entity] object names
    it. *)
type entity =
  | Entity_ssh_pool of string
  | Entity_section of string

val decode_entity : Yojson.Safe.t -> (entity, string) result
(** An unknown [kind] or a missing id fails. *)

val entity_group_key : entity -> string
(** The settings tree's group for an entity. *)

(** A field's entity and the entity's title. The server sends both or
    neither. *)
type field_entity_meta = {
  entity : entity;
  entity_title : string;
}

val keeper_network_key : string

val decode_config_schema : Yojson.Safe.t -> (config_schema, string) result
(** The settings changed in the Settings window. Accounts, models and orders
    are changed on the Models screen, so of the server's two sections about
    them Settings keeps just a Keeper's own context limit and a new Keeper's
    order, under {!Cat_keepers_companies}. A section with an unknown id fails.

    Strictly enforces secret redaction: any field marked [secret = true] or
    [type = "secret"] MUST carry a structured [{ kind = "secret_state"; ... }]
    object rather than a raw string value, or decoding fails with [Error].
    Any other row whose written or shipped value does not fit its kind keeps
    that value (see {!value_fits_kind}) and the rest of the schema decodes. *)

val decode_config_schema_with_meta :
  Yojson.Safe.t ->
  (config_schema * (string * field_entity_meta) list, string) result
(** Decode {!config_schema} together with the server's [entity] /
    [entity_title] metadata keyed by [full_key]. A field that names an entity
    without a title fails. *)

val split_dotted_segments : string -> string list
(** Quote-aware TOML dotted-key splitter: splits on unquoted ['.'] while
    preserving dots inside ["..."] or ['...'] (e.g. [models."gpt-5.6"] ->
    [["models"; "gpt-5.6"]]) and stripping outer segment quotes. *)

val field_leaf_label : lang:Say.lang -> schema_field -> string
(** Localized (KO/EN) human-readable leaf label for a Settings property row:
    the Settings dictionary's word for the key, or else a title-cased leaf key
    (never a raw dotted [full_key]). *)

(** {1 Atomic Config Patch ([/api/v1/config/patch])} *)

type patch_op =
  | Set_scalar of { table : string; key : string; value : string }
  | Set_int of { table : string; key : string; value : int }
  | Set_float of { table : string; key : string; value : float }
  | Set_bool of { table : string; key : string; value : bool }
  | Set_string_array of { table : string; key : string; values : string list }
  | Remove_key of { table : string; key : string }

type patch_request = {
  target : config_target;
  keeper_name : string option;
  expected_sha256 : string option;
  dry_run : bool;
  ops : patch_op list;
}

type diff_hunk = {
  old_start : int;
  old_count : int;
  new_start : int;
  new_count : int;
  header : string;
  lines : string list;
}

type patch_response = {
  applied : bool;
  dry_run : bool;
  target : string;
  changed : bool;
  before_sha256 : string;
  new_sha256 : string;
  snapshot_id : string option;
  snapshot_path : string option;
  reload_scope : reload_scope;
  diff_hunks : diff_hunk list;
  validation_warnings : string list;
}

val keeper_config_file : string -> string
(** The file label in a Keeper patch response. *)

val is_keeper_preview : name:string -> target:config_target -> patch_response -> bool
(** The selected Keeper's dry run has a diff for the open configuration. *)

val encode_patch_request : patch_request -> Yojson.Safe.t
val decode_patch_response : Yojson.Safe.t -> (patch_response, string) result

(** Shared typed categorized TOML config schema projection for both
    [GET /api/v1/config/schema] and GraphQL [Query.configSchema].

    Zero raw secrets are ever serialized on schema reads. Lives in [masc] so
    GraphQL and HTTP handlers share a single SSOT without depending on
    [masc.server]. *)

type config_target =
  | Target_runtime
  | Target_keeper of string
  | Target_keeper_create
  | Target_group of string

type config_category =
  | Cat_runtime_providers
  | Cat_routing_failover
  | Cat_keepers_autonomy
  | Cat_sandbox_infra
  | Cat_memory_knowledge
  | Cat_economy_connectors
  | Cat_observability_ops

val all_config_categories : config_category list
val config_category_title : config_category -> string

type provenance = Shared_types.Config_provenance.t =
  | Prov_default
  | Prov_global
  | Prov_project
  | Prov_keeper
  | Prov_env_override

type reload_scope = Shared_types.Config_reload_scope.t =
  | Hot_reload
  | Next_turn
  | Restart_required

val reload_scope_to_string : reload_scope -> string

type value_state = Shared_types.Config_value_state.t =
  | Optional_unset
  | Inherited
  | Written_as_shipped
  | Written_unlike_shipped
  | Written_unshipped

(** Which side decides a field that both the process environment and the
    target's file can set. *)
type env_precedence =
  | Env_over_file
      (** The environment variable wins while it is set: a value saved to the
          file is used only once the variable is gone. *)
  | File_over_env
      (** A value the file writes wins. The variable answers when the file
          leaves the key out or writes a blank string, which the iMessage
          loader reads as unwritten. *)

val all_of_env_precedence : env_precedence list
val env_precedence_to_string : env_precedence -> string

type env_binding =
  { name : string
  ; precedence : env_precedence
  }

val is_secret_key : table:string list -> string -> bool
(** Whether the value of a key is one to hide: API keys, auth headers, cookies,
    sessions, signing keys, tokens, passwords, private keys and every header an
    account sends. The key is as the file spells it, dots and quotes included,
    and [table] is the path of the table it is in; a full key needs none. *)

val redact_value_secrets : string -> string
val group_file_has_header : string -> bool

val classify_runtime_key_reload_scope : string -> reload_scope

val parse_target :
  target:string option ->
  keeper:string option ->
  (config_target, string * string) result

type field_value =
  | Val_null
  | Val_bool of bool
  | Val_int of int
  | Val_float of float
  | Val_string of string
  | Val_string_list of string list
  | Val_structured of Yojson.Safe.t
  | Val_secret of
      { configured : bool
      ; masked : string
      ; source : string
      }

val registry_default_value :
  Keeper_runtime_setting_registry.setting -> field_value
(** A registry row's default: a number for a numeric row, [Val_null] for one
    that is left unset. *)

(** What a runtime field belongs to, read from its TOML table. A section is any
    table with no kind of its own, named by its id. *)
type entity =
  | Provider of string
  | Exact_lane of string
  | Addon_lane of string
  | Ssh_pool of string
  | Section of string

(** A runtime field's place on screen: its label, the entity it belongs to,
    the entity's title and the group inside that entity. Fields read from
    elsewhere (Keeper files, explicit connector fields) have none. *)
type entity_meta =
  { label : string
  ; entity : entity
  ; entity_title : string
  ; sub_group : string option
  }

type field_spec =
  { table : string
  ; key : string
  ; full_key : string
  ; env : env_binding option
  ; kind : Shared_types.Config_field_kind.t
  ; workspace_pools : string list
    (** For [keeper.remote_endpoint], the endpoint choices that start an
        offline per-Keeper Firecracker workspace, whether default or manual. *)
  ; current_value : field_value
  ; default_value : field_value
  ; provenance : provenance
  ; value_state : value_state
  ; shipped_value : field_value option
      (** What this build's config/runtime.toml holds at [full_key], shown
          as [current_value] is: a secret masked, a credential inside text
          redacted. [value_state] compares the written value with it.
          [None] where the build ships no value, and for every Keeper or
          group field. It is not [default_value]: removing a key the file
          writes does not bring the shipped value back. *)
  ; reload_scope : reload_scope
  ; secret : bool
  ; writable : bool
  ; description : string
  ; problem : string option
      (** Why the setting does nothing as it stands, though the file holds no
          wrong value: what it falls back to cannot be used on this host, or
          the key it needs is not there. For the order of a Keeper, why nobody
          knows it: runtime.toml cannot be read. *)
  ; meta : entity_meta option
  }

type category_spec =
  { category : config_category
  ; id : string
  ; title : string
  ; fields : field_spec list
  }

type schema_data =
  { target : string
  ; keeper : string option
  ; has_keeper_field : bool
  ; file_exists : bool
  ; file_sha256 : string
  ; categories : category_spec list
  }

type error =
  | Refused of string
      (** The target is the definition of a person's Keeper
          ({!Keeper_access.operator_edits_definition}). *)
  | Not_found of string
  | Validation_failed of string
  | Store_unavailable of string

val open_target : config_target -> (unit, error) result
(** Whether the configuration editor opens [target]: {!Refused} for a person's
    Keeper, {!Store_unavailable} when the owner of a Keeper is not known.
    {!read} asks it, and a patch asks it before it reads the file. *)

val read_group :
  base_path:string -> id:string -> (Keeper_group_config.t * string, error) result
(** The group a [Target_group id] names and the text of its file, read as its
    members read it: {!Keeper_group_config.read_one}, then
    {!Keeper_group_config.parse_toml}. {!read} shows this group and a patch
    edits this text, so a file the members cannot read, such as a link or one
    with a blank name, is refused by both and stays as it is. *)

val read : base_path:string -> target:config_target -> unit -> (schema_data, error) result
(** Read and project the categorized config schema for [target], when
    {!open_target} opens it. Keeper group and SSH endpoint choices come
    from readable group files and the workspace runtime registry. Without
    choices the field stays a line. Its stored value is independent of
    the offered choices, including when a declaration has disappeared. *)

val schema_data_to_json : schema_data -> Yojson.Safe.t
(** Render [schema_data] into the exact [/api/v1/config/schema] JSON [data] payload. *)

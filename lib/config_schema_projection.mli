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
val config_category_to_string : config_category -> string
val config_category_title : config_category -> string

type provenance =
  | Prov_default
  | Prov_global
  | Prov_project
  | Prov_keeper
  | Prov_env_override

val provenance_to_string : provenance -> string

type reload_scope = Shared_types.Config_reload_scope.t =
  | Hot_reload
  | Next_turn
  | Restart_required

val reload_scope_to_string : reload_scope -> string

(** How a field's value stands in the target's own file. A runtime field
    written in the workspace runtime.toml compares with the value this build's
    config/runtime.toml holds at the same key. A Keeper or group file has no
    shipped counterpart, so every value written there is unshipped. *)
type value_state =
  | Optional_unset
      (** An optional key the entity accepts. It holds no value and no default. *)
  | Inherited
      (** Not written in the target's file. A default, an environment value or
          the runtime file decides the value. *)
  | Written_as_shipped
      (** Written with the value this build's config/runtime.toml holds. *)
  | Written_unlike_shipped
      (** Written with another value than this build's config/runtime.toml
          holds at the same key. *)
  | Written_unshipped
      (** Written at a key this build ships no value for: a provider, model,
          lane or endpoint the workspace declares, or a Keeper or group file's
          own setting. *)

val all_of_value_state : value_state list
val value_state_to_string : value_state -> string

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

val strip_toml_quotes : string -> string
val split_dotted_key_segments : string -> string list
val split_table_key : string -> string * string
val is_secret_key : string -> bool
val redact_value_secrets : string -> string
val collect_provider_ids_union : string list -> (string, unit) Hashtbl.t
val group_file_has_header : string -> bool

val classify_runtime_key_reload_scope :
  ?known_provider_ids:(string, unit) Hashtbl.t ->
  string ->
  reload_scope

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
  Keeper_runtime_setting_registry.setting -> (field_value, string) result
(** A registry row's default as its kind: a number for a numeric row,
    [Val_null] for one that reads as unset (["(none)"]). [Error] carries text
    the row's kind cannot read, such as a phrase in place of a number. *)

(** What a runtime field belongs to, read from its TOML table. A binding is
    the [[<provider>.<model>]] table that makes a provider serve a model. A
    section is any other table, named by its id. *)
type entity =
  | Provider of string
  | Model of string
  | Binding of
      { provider : string
      ; model : string
      ; model_table : string option
        (** The [[models.<table>]] of the models this binding table serves:
            the runtime's own bindings decide it, so a key the file names by
            an expanded id ([base-low]) and a key whose [efforts] reach
            models of another table both stand with the right table. A
            table whose bindings reach several model tables names the table
            of its first binding. [None] when its bindings name no declared
            model or the file's runtime config does not parse. *)
      }
  | Lane of string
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

val read : base_path:string -> target:config_target -> unit -> (schema_data, error) result
(** Read and project the categorized config schema for [target], when
    {!open_target} opens it. *)

val schema_data_to_json : schema_data -> Yojson.Safe.t
(** Render [schema_data] into the exact [/api/v1/config/schema] JSON [data] payload. *)

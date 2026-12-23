(** The integrations GraphQL [setupInventory] lists: the providers runtime.toml
    declares, the providers the catalog names, and the client and local-server
    connections masc knows. No credential value or file path is in a row. *)

type setup_support = Existing_binding | New_connection | Unsupported
(** [New_connection] and [Existing_binding] are the supported integrations:
    one with a binding already declared is [Existing_binding]. *)

type integration_origin = Runtime_config | Agent_core_catalog | Masc_integration

type credential_kind = Credential_env | Credential_file | Credential_inline | Credential_none

type host_login = Add_account | Sign_in | Unavailable [@@deriving enumerate]

(** [enabled] and [credential_kind] are declared only for a provider in
    [Runtime_config]; the catalog prototypes and named integrations carry
    neither. [api_key_writable] is {!Runtime_setup_credentials.accepts_api_key}
    for a declared provider and false for the rest, which are not in
    [runtime.toml] to write a key into. *)
type integration =
  { id : string
  ; display_name : string
  ; protocol : string option
  ; choice : Runtime_setup_spec.choice option
  ; official_login : bool
  ; host_login : host_login
  ; origin : integration_origin
  ; configured_runtime_ids : string list
  ; setup_support : setup_support
  ; enabled : bool option
  ; credential_kind : credential_kind option
  ; api_key_writable : bool
  ; http_catalog_models_available : bool
  }

val integrations : Runtime_schema.config -> integration list

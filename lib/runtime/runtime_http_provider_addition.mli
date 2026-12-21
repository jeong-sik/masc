(** Adding a catalog HTTP API-key provider (or additional catalog models for an
    already-declared one) to runtime.toml. The rendered tables come from
    {!Runtime_setup_spec.render}, matching the setup wizard's named catalog
    format. Nothing here reads or writes a file or stores secrets. *)

type model =
  { id : string
  ; label : string
  ; max_context : int
  ; default_reasoning_effort : string option
  ; supports_tools : bool
  ; supports_image_input : bool option
  ; supports_streaming : bool
  }

type error =
  | Unknown_provider of string
  | Provider_takes_no_api_key of string
  | Catalog_unavailable of string
  | Catalog_changed of string
  | No_models
  | Repeated_model of string
  | Unknown_model of string
  | Model_slug_collision of string * string
  | Invalid_selection of string
  | Unparsable_configuration of Runtime_toml.parse_error list
  | Provider_already_declared of string
  | Provider_not_declared of string
  | Provider_disabled of string
  | Provider_not_http of string
  | Provider_surface_mismatch of string
  | Model_already_declared of string
  | Binding_already_declared of string

val error_message : error -> string

val display_name_of_catalog_id : string -> string

val model_slug : string -> string

val choice_of_catalog_kind :
  Llm_provider.Provider_config.provider_kind -> Runtime_setup_spec.choice

type catalog
(** The provider, model list and snapshot captured by one selection. *)

val catalog_models : provider_id:string -> (string * catalog, error) result
(** The display name and tool-capable models in the active provider catalog. *)

val models : catalog -> model list

val declared_model_api_names : Runtime_schema.config -> provider_id:string -> string list
(** Deduplicated [api_name] values already bound to [provider_id] in declared
    order. *)

type t

val provider_id : t -> string
val check_catalog : t -> (unit, error) result
(** Classify a concurrent publication when a guarded edit was refused. *)

val validate_selection : catalog:catalog -> string list -> (unit, error) result
(** Check the selected IDs before storing credentials. A new publication
    invalidates an earlier selection, even when it reuses the provider ID. *)

val make_new_provider :
  credential_path:string -> catalog:catalog -> string list -> (t, error) result

val make_additional_models : catalog:catalog -> string list -> (t, error) result

val append : t -> string -> (string * string list, error) result
(** Append the rendered tables to runtime.toml [text]. Returns
    [(updated_text, runtime_ids)]. *)

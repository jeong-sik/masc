(** Adding a signed-in Codex or Claude Code account to runtime.toml with the
    models the operator chose: one provider that names the account home, and
    for each model its model table and binding. The text is what
    {!Runtime_setup_spec.render} writes for the same selection, so the rows
    read like the ones the setup wizard writes. The first model is the
    provider's wizard default. Nothing else of runtime.toml changes, so no
    lane, default runtime or Keeper uses the account until the operator
    points one at it. Nothing here reads or writes a file. *)

type error =
  | No_models
  | Repeated_model of string
  | Unknown_model of string  (** Not a catalog model of the client. *)
  | Invalid_selection of string  (** The id is ambiguous or the runtime specification refused the selection. *)
  | Unparsable_configuration of Runtime_toml.parse_error list
  | Already_declared of string
      (** The provider of runtime.toml that declares the account home already. *)
  | Model_declared of string
      (** A model table under the addition's model key already exists in
          runtime.toml with settings that differ from the generated catalog
          defaults; identical shared model tables are reused automatically. *)

val error_message : error -> string

type t

val make :
  client:Runtime_client_models.client ->
  account_home:string ->
  catalog:Runtime_client_models.model list ->
  string list ->
  (t, error) result
(** The addition of the models named, each a model id of [catalog], in the
    order named. Context and image input are the catalog's. *)

val provider_id : t -> string

val runtime_ids : t -> string list
(** The runtimes the addition declares, in the order of the models named. *)

val append : t -> string -> (string, error) result
(** runtime.toml [text] with the addition appended. Reuses existing
    [[models.<model_key>]] tables whose fields match the catalog spec verbatim;
    refused when [text] does not parse, a provider of it declares the account
    home already, or an existing [[models.<model_key>]] table carries
    conflicting settings. *)

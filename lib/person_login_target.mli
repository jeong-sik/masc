(** What a person may log in to in multi-account mode: the integration is a
    provider that runtime.toml declares, of an official client that keeps its
    credential in the home of the account. Moved out of
    [Server_setup_account_login] so that the answer of what a person may
    connect can be built where [Graphql_api] reaches it. *)

(** Why a person may not log in to an integration. *)
type person_refusal =
  | Invalid_integration
      (** The id is not a valid {!Authz_types.Integration_id.t}. *)
  | Not_declared
      (** No provider of runtime.toml has the id. The account a person makes
          is used only through the provider its login names
          ({!Runtime_account_runtime.of_template}). *)
  | No_login of Server_runtime_setup_actions.error
      (** The provider has no official-client login or its executable path
          could not be resolved for this login. *)
  | Host_keyring_without_owner of Runtime_setup_login_client.client
      (** Host OS-keyring / CLI-store ACP clients (Mistral Vibe, Kimi Code,
          Antigravity ACP): their credentials are shared on the host rather than
          isolated per multi-account person. *)

(** The sentence [Server_setup_account_login.start] answers a person with. *)
val person_refusal_message : person_refusal -> string

(** The login a person may start for [integration_id]: a provider runtime.toml
    declares, whose login target resolves, of a client that keeps its
    credential in the home of the account. [Server_setup_account_login.start] asks this of a person
    before any login starts. The list of what a person may connect uses
    {!person_client} without resolving the executable. *)
val person_target :
  Runtime_schema.config ->
  integration_id:string ->
  (Server_runtime_setup_actions.login_target, person_refusal) result

(** The client offered to a person, before executable lookup. *)
val person_client :
  Runtime_schema.config ->
  integration_id:string ->
  (Runtime_setup_login_client.client, person_refusal) result

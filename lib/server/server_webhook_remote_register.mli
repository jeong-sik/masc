(** One-click remote webhook auto-registration for GitHub and Linear.

    Reads an already-provisioned inbound webhook binding's signing secret on
    the host via {!Lane_webhook_binding.read_inbound_secret_for_remote_registration},
    derives the authoritative public [https://] endpoint strictly from the
    server's active tunnel or configured public base URL (never from browser
    input), and registers the webhook directly over in-memory TLS
    ({!Masc_http_client.post_sync}) so secrets never enter CLI arguments or
    round-trip through the browser. *)

type provider =
  | Github
  | Linear

type http_post =
  url:string ->
  headers:(string * string) list ->
  body:string ->
  (int * string, string) result

type credential_source =
  | Repositories_token
  | Keeper_identity of string

type github_request = {
  repo_slug : string;
  events : string list;
  credential : credential_source;
}

type linear_scope

val linear_scope : team_id:string option -> all_public_teams:bool -> (linear_scope, string) result
(** Choose exactly one team or all public teams. A blank or malformed ID
    cannot expand a team-specific subscription to every public team. *)

type linear_request = {
  keeper : string;
  scope : linear_scope;
  resource_types : string list;
  label : string option;
}

type linear_team = {
  id : string;
  key : string;
  name : string;
}

type registration_receipt = {
  provider : provider;
  remote_id : string;
  target_label : string;
  endpoint_url : string;
  events : string list;
  active : bool;
  manage_url : string option;
}

type register_error =
  | Invalid_request of string
  | Public_https_required of string
  | Declaration_changed
  | Forbidden of string
  | Binding_error of string
  | Credential_unavailable of string
  | Duplicate_webhook of string
  | Github_creation_unconfirmed of { status : int; reason : string }
  | Remote_rejected of { status : int; message : string }
  | Transport_failed of string

val provider_to_string : provider -> string
val register_error_to_string : register_error -> string
val receipt_to_json : registration_receipt -> Yojson.Safe.t

val github_allowed_events : string list
val github_default_events : string list
val linear_allowed_resource_types : string list
val linear_default_resource_types : string list

val validate_github_repo_slug : string -> (string * string, string) result
(** Validate [owner/repo] strictly without path traversal or extra segments. *)

val validate_github_events : string list -> (string list, string) result
val validate_linear_resource_types : string list -> (string list, string) result

val build_public_webhook_url :
  public_origin:string ->
  installation_id:string ->
  binding_id:string ->
  (string, string) result
(** Build the authoritative [https://<public-origin>/api/v1/lane-webhooks/<install>/<binding>]
    URL after validating [public_origin] is a public multi-label [https://]
    origin and both path components are safe. *)

val default_http_post : http_post
(** In-memory HTTPS POST backed by {!Masc_http_client.post_sync} (15s timeout,
    zero subprocesses, zero argv secret exposure). Must be invoked on an Eio
    fiber. *)

val list_linear_teams :
  ?http_post:http_post ->
  token:string ->
  unit ->
  (linear_team list, string) result

val register_github_direct :
  ?http_post:http_post ->
  token:string ->
  repo_slug:string ->
  endpoint_url:string ->
  secret:string ->
  events:string list ->
  unit ->
  (registration_receipt, register_error) result
(** Pure/testable GitHub [POST /repos/{owner}/{repo}/hooks] caller. *)

val register_linear_direct :
  ?http_post:http_post ->
  token:string ->
  endpoint_url:string ->
  secret:string ->
  scope:linear_scope ->
  resource_types:string list ->
  label:string ->
  unit ->
  (registration_receipt, register_error) result
(** Pure/testable Linear GraphQL [webhookCreate] caller. *)

val targets_json :
  ?http_post:http_post ->
  config:Workspace.config ->
  protocol:Lane_webhook_config.protocol ->
  keepers:string list ->
  linear_keeper_for_teams:string option ->
  unit ->
  Yojson.Safe.t
(** Inspect available GitHub repositories/credentials or Linear credentials
    and teams for the caller's authorized [keepers] list. Never returns tokens.
    [credentials_error] names a Linear login or the server's GitHub token that
    could not be read, which [credentials] leaves out. *)

val register_github :
  ?http_post:http_post ->
  config:Workspace.config ->
  installation_id:string ->
  binding_id:string ->
  expected_source_revision:Agent_core_sha256.t ->
  allow_keeper:(string -> bool) ->
  request:github_request ->
  unit ->
  (registration_receipt, register_error) result

val register_linear :
  ?http_post:http_post ->
  config:Workspace.config ->
  installation_id:string ->
  binding_id:string ->
  expected_source_revision:Agent_core_sha256.t ->
  allow_keeper:(string -> bool) ->
  request:linear_request ->
  unit ->
  (registration_receipt, register_error) result

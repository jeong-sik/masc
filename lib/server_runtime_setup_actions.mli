(** The workspace runtime.toml as the setup surface reads it, and the official
    client that logs in to an integration of its inventory. Callers bind
    [base_path] to the authenticated workspace. *)
type config_unread = Unreadable of string | Unparsable of Runtime_toml.parse_error list
(** Why the workspace runtime.toml could not be used: [Unreadable] carries the
    loader's account of a file it could not read, [Unparsable] the parser's
    errors for a file it read. *)
type error = Invalid_request | Configuration_unavailable of config_unread | Unsupported_connection
  | Executable_path_unavailable of Runtime_official_cli_install.path_error
(** [Invalid_request]: the integration id names no single row of the setup
    inventory, or the row's protocol or command is not usable text.
    [Unsupported_connection]: the integration does not use the kind of
    account asked for. Setup knows no choice for it, no official client logs
    in to it, or, for a key account, its HTTP provider takes no key. *)
val error_message : error -> string
type login_target = {
  client : Runtime_setup_login_client.client;
  cli_path : string;
  spawn_path : string;
}
(** [cli_path] is the catalog's original command spelling and scopes account
    references; [spawn_path] is that command resolved to the executable the
    login process spawns. *)
val login_target_of_config : Runtime_schema.config -> integration_id:string -> (login_target, error) result
(** Resolve the operator's official client and executable from a runtime.toml
    already read with {!config}. Reject credential locations this sign-in
    cannot update. [spawn_path] is resolved in the server working
    directory, before the login process moves to the account home. *)
val login_declaration_of_config : Runtime_schema.config -> integration_id:string ->
  (Runtime_setup_login_client.client * string, error) result
(** The configured client and command spelling, before executable lookup.
    Personal accounts can use the declaration as their own template.
    Use {!login_target_of_config} for operator sign-in. *)
val client_row_of_config : Runtime_schema.config -> Runtime_setup_login_client.native -> string option
(** The id of the setup inventory row a login makes a new account of the
    client through: a Codex or Claude Code row that no provider of runtime.toml
    declares, the first in the inventory's order. [None] when the inventory has
    none. *)
val resolve_login_target : Runtime_setup_login_client.client -> command:string ->
  (login_target, error) result
val login_target_of_service : Runtime_service.t -> (login_target, error) result
(** The client a new account of the service signs in with, under the name it
    installs as. [Unsupported_connection] when masc runs no sign-in of it. *)

val config_path : base_path:string -> string
(** The runtime.toml {!config} reads, [<base_path>/.masc/config/runtime.toml].
    A writer of the file for the routes that call {!config} writes this
    path. *)

val config : base_path:string -> (Runtime_schema.config, error) result
(** The runtime.toml of the workspace, parsed. A file that cannot be read is
    [Configuration_unavailable (Unreadable _)] and one that does not parse is
    [Configuration_unavailable (Unparsable _)]; either way the reason, with the
    file's path, goes to the server log, and {!error_message} keeps it out of
    the answer. *)

(** Connection-only configuration projection for an isolated client: a
    readiness check, or a run that takes every tool from MASC.
    No inherited MCP servers, plugins, hooks, skills, or instructions are copied.
    Retired inline [profile]/[profiles] settings are rejected instead of being
    reinterpreted as a connection the installed client no longer selects. *)

(** What the private home is for. Both carry the connection and nothing else
    from the source home. *)
type purpose =
  | Verification
  (** A readiness client, or a run that takes every tool from MASC: hooks are
      off with every other extension, and so is each built-in tool a feature
      key can remove. *)
  | Asks_first
  (** A client started with a pre-tool hook
      ({!type:Runtime_codex_app_server.pre_tool_hook}): the home does not turn
      hooks off. Everything else is as in [Verification]. *)

val project_config :
  ?disabled_mcp_servers:string list -> ?purpose:purpose -> string -> (string, string) result
(** [purpose] defaults to [Verification]. *)

val auth_path : codex_home:string -> string
(** Where Codex keeps a file-backed login under [codex_home] (its [CODEX_HOME]). *)

val prepared_as : purpose -> home:string -> bool
(** Whether [home]'s configuration turns off exactly the features a home
    prepared for this purpose turns off. A home that cannot be read is not. *)

(** The files of the source home a private home shares by a symbolic link
    and never copies. *)
type shared_login_file =
  | Login (** [auth.json]: the file-backed login. *)
  | Writer_lock
  (** [auth.lock]: the lock Codex takes in its home before it reads a login
      to change it. *)

val shared_login_files : shared_login_file list
val shared_login_file_name : shared_login_file -> string

val source_lock_files : string list
(** The lock files a Codex started in a private home may create in the
    source home: {!constructor:Writer_lock} through its link, and the lock
    Codex takes beside the file a login resolves to. *)

val prepare :
  ?purpose:purpose -> source_home:string -> directory:string -> unit -> (string, string) result
(** Create a private CODEX_HOME under the caller-owned ephemeral directory.
    When the source home holds a file-backed login, the private home gets a
    symbolic link to each of {!val:shared_login_files} there, so a login
    Codex refreshes is written to the source home's file. The login is never
    copied, and the original configuration is never copied or changed.
    Removing the private home must remove the links and not what they name.
    The caller supplies the already selected source; HOME is never reselected.
    Keyring-only credentials are not extracted into files by verification.
    [purpose] defaults to [Verification]. *)

val directory_prefix : string
(** What the name of a temporary folder made for one private home starts with.
    The process id of the server that made it follows, and the startup sweep
    removes the folder once that process is gone. *)

val mcp_servers_off : string list -> string
(** The [-c] override that turns off each MCP server named. The override
    merges into the home's [mcp_servers]: a server it does not name stays
    on. *)

val configured_server_names : home:string -> (string list, string) result
(** The MCP servers [home]'s config.toml declares; none when the home has no
    config.toml. A file that cannot be read or parsed is an error. *)

val cli_overrides : home:string -> string list
(** Explicit CLI overrides prevent system or ancestor layers re-enabling tools. *)

val credentials_store_key : string
val credentials_store_file : string
(** The Codex [config.toml] setting that keeps the login in [auth.json] under
    [CODEX_HOME] instead of the OS keyring:
    the setting assembled from [credentials_store_key] and [credentials_store_file].
    Verification homes set
    it, and the TUI account form asks the operator to set it in a new home. *)

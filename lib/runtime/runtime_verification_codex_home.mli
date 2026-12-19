(** Connection-only configuration projection for an isolated readiness client.
    No inherited MCP servers, plugins, hooks, skills, or instructions are copied.
    Retired inline [profile]/[profiles] settings are rejected instead of being
    reinterpreted as a connection the installed client no longer selects. *)

(** What the private home is for. Both carry the connection and nothing else
    from the source home. *)
type purpose =
  | Verification
  (** A readiness client: hooks are off with every other extension. *)
  | Asks_first
  (** A client started with a pre-tool hook
      ({!type:Runtime_codex_app_server.pre_tool_hook}): the home does not turn
      hooks off, and image viewing and sleep are off as well. *)

val project_config :
  ?disabled_mcp_servers:string list -> ?purpose:purpose -> string -> (string, string) result
(** [purpose] defaults to [Verification]. *)

val auth_path : codex_home:string -> string
(** Where Codex keeps a file-backed login under [codex_home] (its [CODEX_HOME]). *)

val prepared_as : purpose -> home:string -> bool
(** Whether [home]'s configuration turns off exactly the features a home
    prepared for this purpose turns off. A home that cannot be read is not. *)

val prepare :
  ?purpose:purpose -> source_home:string -> directory:string -> unit -> (string, string) result
(** Create a private CODEX_HOME under the caller-owned ephemeral directory. Copies
    auth.json if present; never copies or changes the original configuration.
    The caller supplies the already selected source; HOME is never reselected.
    Keyring-only credentials are not extracted into files by verification.
    [purpose] defaults to [Verification]. *)

val cli_overrides : home:string -> string list
(** Explicit CLI overrides prevent system or ancestor layers re-enabling tools. *)

val credentials_store_key : string
val credentials_store_file : string
(** The Codex [config.toml] setting that keeps the login in [auth.json] under
    [CODEX_HOME] instead of the OS keyring:
    the setting assembled from [credentials_store_key] and [credentials_store_file].
    Verification homes set
    it, and the TUI account form asks the operator to set it in a new home. *)

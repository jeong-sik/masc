(** Starts the codex app-server, feeds it, and stops it. *)

val executable_folder : string -> string
(** [executable_folder real_path] is the folder of the client's install that
    the full profile carves out when a refused folder strictly holds it (on
    both Linux and macOS). On Linux Codex's file-system sandbox helper runs
    the client's own executable inside bubblewrap, and under
    [extends = ":workspace"] a denied parent directory hides a ["read"] child.
    If a refused folder equals this folder, starting the client fails with
    [Invalid_config] before spawning instead of reopening the refused folder.
    [real_path] is the real path the client is started by.
    - The standalone installer's [releases/<version>/bin/codex]: the version
      folder, which holds [codex-package.json] and the tools the client runs.
    - npm's [node_modules/@openai/codex/bin/codex.js]: the [@openai] folder,
      which holds the platform package with the native executable.
    - Any other path is the executable itself: its folder. *)

val mark_shutting_down : unit -> unit
(** Signal that the MASC host entered graceful shutdown so an EOF from the
    app-server is classified as {!error.Runtime_shutting_down}. Lock-free and
    async-signal-safe. *)

val is_shutting_down : unit -> bool
(** One image attached to a turn. [base64_data] is the raw base64 payload with
    no data-URL prefix and no newlines; the app-server [image] input variant
    takes an inline data URL, which this module builds. *)

val login_environment : account_home:string -> (string array, Runtime_codex_error.error) result
(** The environment of the login CLI on [account_home], which the login
    creates the account in. It starts no CLI itself, and no turn or read runs
    on it: those take an {!authorized_account}. *)

val with_spawned_client : ?on_context_submission:(Runtime_codex_wire.context_submission_method -> unit) -> ?authorize_input:(unit -> (unit, string) result) -> mgr:[> [> `Generic ] Eio.Process.mgr_ty ] Eio.Resource.t -> clock:[> float Eio.Time.clock_ty ] Eio.Time.clock -> cwd:Eio.Fs.dir_ty Eio.Path.t -> account:Runtime_official_account.codex Runtime_account_access.authorized -> Runtime_codex_config.config -> (Runtime_codex_wire.io -> ('a, Runtime_codex_error.error) result) -> ('a, Runtime_codex_error.error) result

val native_cwd : [> Eio__.Fs.dir_ty ] Eio.Path.t -> (string, Runtime_codex_error.error) result

val validate_process_config : Runtime_codex_config.config -> (unit, Runtime_codex_error.error) result

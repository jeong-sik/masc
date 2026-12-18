(** A Keeper's own Slack app: reading the app files when the server starts
    and deciding what each one becomes (RFC a-keeper-has-its-own-slack-app
    §3.1, §3.3 step 1, §3.7). *)

type tokens = { app_token : string; bot_token : string }

val read_app_file : string -> (tokens, Slack_app.refusal) result
(** Both [app_token] and [bot_token], as non-empty TOML strings. An
    unreadable or non-TOML file is [Invalid_file]; a missing or empty key is
    [Missing_token]. *)

val read_app_file_if_present : string -> (tokens option, Slack_app.refusal) result
(** Single-open optional variant of {!read_app_file} for reconciliation paths.
    Returns [Ok None] only when the path is genuinely absent ([ENOENT] on both
    [open] and [lstat]). Permission errors, [ENOTDIR], broken symbolic links,
    and malformed TOML return [Error] rather than looking absent. *)

(** What one app file becomes. *)
type decision =
  | Refused of Slack_app.refusal
  | Starts of tokens

val decide : (string * (tokens, Slack_app.refusal) result) list -> (string * decision) list
(** For each Keeper with an app file, in order: the file's own refusal; a
    token another Keeper's file uses → [Same_token_as] that Keeper, for both;
    otherwise [Starts]. *)

type loaded = {
  decisions : (string * decision) list;
  stray_files : string list;
      (** Files in {!Slack_apps.apps_dir} that name no Keeper. *)
}

val load : config:Workspace.config -> (loaded, string) result
(** Reads the app files of the declared Keepers, then {!decide}s. [Error]
    when the Keeper names or the folder cannot be read; no Keeper app starts
    then. *)

val declared_keeper_names : Workspace.config -> (string list, string) result
(** Sorted unique union of persisted and TOML-configured Keeper names for
    [config], using the same authority as {!load}. *)

val find_duplicate_token :
  base_path:string ->
  except_keeper:string ->
  tokens ->
  (string option, string) result
(** The Keeper, other than [except_keeper], whose in-memory started app or
    [.toml] file under {!Slack_apps.apps_dir} uses a token of [tokens]. Never
    returns or logs any token value. *)

(** Outcome stage when {!write_app_file} fails.
    - [Write_before_rename]: the target TOML file was NOT replaced on disk.
    - [Write_after_rename]: the target TOML file WAS atomically replaced on
      disk and only the post-rename parent-directory sync failed; callers MUST
      converge live in-memory/gateway state with the new file before reporting
      the error. *)
type write_error =
  | Write_before_rename of string
  | Write_after_rename of string

val write_error_to_string : write_error -> string

val write_app_file :
  base_path:string ->
  keeper_name:string ->
  app_token:string ->
  bot_token:string ->
  (unit, write_error) result
(** Atomically write [<base>/.masc/connectors/slack/apps/<safe_filename keeper>.toml]
    via temp file + [0o600] permissions + atomic rename, creating the parent
    apps directory with [0o700]. Never includes tokens in error messages. *)

val delete_app_file :
  base_path:string ->
  keeper_name:string ->
  (bool, string) result
(** Delete [keeper_name]'s app file if present. Returns [Ok true] when a file
    was removed, [Ok false] when it was already absent, or [Error] on I/O
    failure. *)

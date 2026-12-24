(** A Keeper's own Slack app: reading the app files when the server starts
    and deciding what each one becomes (RFC a-keeper-has-its-own-slack-app
    §3.1, §3.3 step 1, §3.7). *)

type tokens = { app_token : string; bot_token : string }

val read_app_file : string -> (tokens, Slack_app.refusal) result
(** Both [app_token] and [bot_token], as non-empty TOML strings. An
    unreadable or non-TOML file is [Invalid_file]; a missing or empty key is
    [Missing_token]. *)


(** What one app file becomes. *)
type decision =
  | Refused of Slack_app.refusal
  | Starts of tokens

val decide :
  ?reservations:(string * string) list ->
  (string * (tokens, Slack_app.refusal) result) list -> (string * decision) list
(** For each Keeper with an app file, in order: the file's own refusal; a
    token another Keeper's file uses → [Same_token_as] that Keeper, for both;
    two distinct files reserving the same app ID → [Invalid_file] for both;
    otherwise [Starts]. *)

type loaded = {
  decisions : (string * decision) list;
  reservations : (string * string) list;
      (** App IDs recorded for Keeper files by a previous verified save.
          Legacy files carry only their tokens. *)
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

val orphan_apps : config:Workspace.config -> ((string * string) list, string) result
(** Pairs of canonical Keeper name and basename for recognizable app files
    with no declared Keeper. Neither directories nor tokens leave the store. *)

type file_check =
  | Token_conflict of string
  | Other_reservations of (string * string) list

val check_files :
  base_path:string ->
  except_keeper:string ->
  tokens ->
  (file_check, string) result
(** Under the app CRUD lock, reject shared tokens and collect the other
    Keeper names and saved app IDs in one pass, including orphan files.
    Never returns or logs a token. *)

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
  app_id:string ->
  app_token:string ->
  bot_token:string ->
  (unit, write_error) result
(** Atomically write [<base>/.masc/connectors/slack/apps/<safe_filename keeper>.toml]
    via temp file + [0o600] permissions + atomic rename, creating the parent
    apps directory with [0o700]. [app_id] comes from the verified bot.
    Never includes tokens in error messages. *)

type removal = Keeper_app | Orphan_only
type deletion_error = Keeper_conflict | Names_unread | Delete_failed of string

val delete_app_file :
  config:Workspace.config ->
  keeper_name:string ->
  removal:removal ->
  (bool, deletion_error) result
(** Under the app CRUD lock, remove the named app. [Keeper_app] is for a
    declared Keeper checked by the caller. [Orphan_only] rechecks membership
    and current reservations under the Keeper lifecycle lock. [Ok false]
    means no eligible file. *)

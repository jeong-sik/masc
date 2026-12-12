(** A Keeper's own Slack app: reading the app files when the server starts
    and deciding what each one becomes (RFC a-keeper-has-its-own-slack-app
    §3.1, §3.3 step 1, §3.7). *)

type tokens = { app_token : string; bot_token : string }

val read_app_file : string -> (tokens, Slack_app.refusal) result
(** Both [app_token] and [bot_token], as non-empty TOML strings. An
    unreadable or non-TOML file is [Invalid_file]; a missing or empty key is
    [Missing_token]. *)

type rows = { channels : string list; direct_messages : string list }
(** The shared-app binding rows that point at a Keeper: channel ids, and the
    team ids of its direct-messages rows. *)

type shared_tokens = { shared_app_token : string option; shared_bot_token : string option }

(** What one app file becomes. *)
type decision =
  | Stays_shared of Slack_app.not_started  (** The Keeper keeps the shared route. *)
  | Starts of tokens

val decide :
  shared:shared_tokens ->
  rows_for:(string -> (rows, Channel_gate_binding_store.binding_store_error) result) ->
  (string * (tokens, Slack_app.refusal) result) list ->
  (string * decision) list
(** For each Keeper with an app file, in order: rows unreadable →
    [Rows_unreadable]; rows pointing at it → [Rows_remain]; the file's own
    refusal; a token the shared app uses → [Same_token_as Shared]; a token
    another Keeper's file uses → [Same_token_as] that Keeper, for both;
    otherwise [Starts]. *)

type loaded = {
  decisions : (string * decision) list;
  stray_files : string list;
      (** Files in {!Slack_apps.apps_dir} that name no Keeper. *)
}

val load : config:Workspace.config -> shared:shared_tokens -> (loaded, string) result
(** Reads the app files of the declared Keepers and the binding rows, then
    {!decide}s. [Error] when the Keeper names or the folder cannot be read;
    no Keeper app starts then. *)

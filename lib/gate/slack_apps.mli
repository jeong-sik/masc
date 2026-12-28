(** What each Keeper's Slack app has learned: its app file's verdict, its
    connection phase, the bot identity from [auth.test], its workspace id
    and the scopes Slack granted its bot token; and the connector's startup
    error (RFC a-keeper-has-its-own-slack-app §3.2, §3.3).

    In-memory only, so every app starts each process with no entry. An app
    with no entry reads as not started: disconnected, no bot identity, no
    workspace. Status readers may run on another domain, so the table is one
    [Atomic] holding an immutable map.

    Each value has one setter, and the setter tells the Slack connector's
    readers ({!Gate_connector_announce.changed}) when the value changed.
    Writers cannot change a value without that announcement. *)

val set_connection : keeper_name:string -> Slack_gateway_state.connection_state -> unit
(** Announces when the connection moves to another phase
    ({!Slack_gateway_state.same_phase}). Must not yield: the socket loop calls
    it inside the state-machine step that moved the connection.

    The app's entry follows: [Failed reason] closes it with that reason, and
    an [Open] app is [connected] only while the socket is [Connected].
    [Closed] is never overwritten. *)

val set_workspace_id : keeper_name:string -> string option -> unit
(** Announces when the value differs from the stored one. *)

val set_granted_scopes : keeper_name:string -> string list option -> unit
(** Announces when the value differs from the stored one. No clear is
    needed: {!upsert_keeper_app} and {!begin_keeper_app_load} drop the app's
    observation before it opens, so a new token never shows the old token's
    scopes. *)

val set_startup_error : string option -> unit
(** The connector-wide startup error: the gateway did not start, so no
    Keeper app is saved or speaks until it clears. Announces when the value
    differs from the stored one. *)

val startup_error : unit -> string option

(** {1 A Keeper's own app} (RFC a-keeper-has-its-own-slack-app §3.1–§3.3) *)

val apps_dir : base_path:string -> string
(** [<base>/.masc/connectors/slack/apps]: the server-only app files. *)

val app_file : base_path:string -> keeper_name:string -> string
(** [<apps_dir>/<safe_filename keeper>.toml], the name rule of
    [ssh/redaction]. *)

(** What an app file became. A starting app keeps its bot token for
    {!bot_token_for}; it starts {!Slack_app.Verifying}. *)
type keeper_start =
  | Not_starting of Slack_app.refusal
  | Starting of { bot_token : string }
  | Bot_checked of { bot_token : string; bot : Slack_app.bot_identity }
      (** [auth.test] and [bots.info] have completed for this exact token.
          There is no socket authority until a matching hello. *)

(** What reading the app folder found beside each Keeper's file (RFC
    a-keeper-has-its-own-slack-app §3.1). *)
type folder_problem =
  | Folder_unread of string
      (** The Keeper names or the folder could not be read; no Keeper app
          starts. *)
  | Stray_file of string  (** A file named for no Keeper. *)

val begin_keeper_app_load : unit -> unit
(** Mark discovery pending before installing owner executors, and clear the
    startup error and every app's observation. Until {!set_keeper_apps}, no
    Keeper's app is known. *)

val set_keeper_apps :
  ?reservations:(string * string) list ->
  folder_problems:folder_problem list -> (string * keeper_start) list -> unit
(** Once, when the server starts, by Keeper name. Replaces every Keeper entry
    and the folder problems, and announces. [reservations] pairs each Keeper
    with its previously saved app ID. It cannot authorize a socket. *)

val upsert_keeper_app : keeper_name:string -> keeper_start -> unit
(** Atomically insert or replace [keeper_name]'s entry (starting
    {!Slack_app.Verifying} for [Starting]), clear any stale connection,
    workspace or scopes for that app, and announce
    ({!Gate_connector_announce.changed}). *)

val remove_keeper_app : keeper_name:string -> unit
(** Atomically remove [keeper_name]'s entry, its socket observation and the
    corresponding stray-file warning. Announce when something changed. *)

val duplicate_bot_token_owner :
  ?except_keeper:string -> bot_token:string -> unit -> string option
(** The Keeper, other than [except_keeper], whose started app holds
    [bot_token] in memory. Never returns or logs any token value. *)

val verify_file_bot :
  keeper_name:string ->
  bot_token:string ->
  identify:(bot_token:string -> on_scopes:(string list option -> unit) ->
            (Slack_app.bot_identity, Slack_app.slack_call_error) result) ->
  (Slack_app.bot_identity * string list option, Slack_app.slack_call_error) result option
(** Record scopes during identification and reserve the checked app ID
    before starting its socket. Return the identity and the scopes
    observed for this opening. Return [None] if this file's verifying slot
    is no longer current or its saved app ID disagrees with Slack (closed
    with [App_id_mismatch]). Only a matching hello can open the app. *)

val app_claimant : except_keeper:string -> app_id:string -> string option
(** An identified bot holds its app ID while awaiting hello. A missing
    or mismatched socket ID releases only that provisional claim. A stale
    hello cannot release another bot's claim. Saved IDs, established apps
    and verified conflicts remain reserved until replacement or removal. *)

type assignment = Available | Assigned of string | Identification_pending

val check_assignment : keeper_name:string -> bot_token:string -> app_id:string -> assignment
(** Compare in one snapshot. While an older file without an app ID awaits
    identification, only an existing registration may rotate in place. *)

val discovery_pending : unit -> bool
(** [true] while the Slack connector is enabled, {!begin_keeper_app_load}
    has not yet been settled by {!set_keeper_apps}, and no startup error is
    recorded. Callers use this to avoid treating an undiscovered Keeper as
    one without an app. *)

val keeper_app : keeper_name:string -> Slack_app.keeper_app_entry option
(** [None] when the Keeper has no app file. *)

val claim_keeper_hello :
  keeper_name:string ->
  bot:Slack_app.bot_identity ->
  app_id:string option ->
  (unit, Slack_app.identity_rejection) result
(** A Keeper app received [hello] naming [app_id]. In one update, in order:
    no app id is [Hello_without_app_id]; an app id other than
    [bot.bot_app_id] is [App_id_mismatch]; an app ID claimed by another
    Keeper is [Same_app_as]. Both are closed until reconfigured. A third
    claimant cannot use a conflict to become the sole open app. A rejection closes
    this app; otherwise it is [Open { bot; connected = true }]. An app
    another app already closed returns that reason. An entry that is
    [Not_started], [Closed (Rejected _ | Gateway_unavailable)] or missing is
    left alone and returns [Ok ()]: no gateway runs for it, and nothing is
    delivered for an app that is not [Open]. *)

val bot_of_another_app : keeper_name:string -> user_id:string -> bool
(** Whether [user_id] is the bot of an [Open] Keeper app other than
    [keeper_name]'s (RFC a-keeper-has-its-own-slack-app §3.5). *)

val keeper_name_of_bot_user_id : user_id:string -> string option
(** The Keeper whose [Open] own app owns [user_id], if any (RFC
    a-keeper-has-its-own-slack-app §3.4 mention rewriting). *)

val connected_for_keeper : keeper_name:string -> bool
(** Whether the Keeper's own app is [Open] with a connected socket (RFC
    a-keeper-has-its-own-slack-app §3.6). *)

(** One Keeper's own Slack app as read from {!snapshot} without tokens. *)
type keeper_app_snapshot = {
  keeper_name : string;
  entry : Slack_app.keeper_app_entry;
  gateway_state : Slack_gateway_state.connection_state;
  workspace_id : string option;
  granted_scopes : string list option;
}

(** One atomic observation of the connector's startup error, every Keeper
    app file, and any folder problems (RFC a-keeper-has-its-own-slack-app
    §3.9). *)
type apps_snapshot = {
  startup_error : string option;
  keepers : keeper_app_snapshot list;  (** Sorted by [keeper_name]. *)
  stray_files : string list;  (** Sorted. *)
  folder_unread : string option;
  problems : string list;
      (** Operator-facing Keeper app and folder problem strings captured from
          the same table snapshot as [keepers] and [stray_files]. *)
}

val snapshot : unit -> apps_snapshot
(** Never exposes [app_token] or [bot_token]. *)

val any_keeper_app_connected : unit -> bool
(** Whether at least one [Open] Keeper app currently has a connected socket. *)

val open_keeper_bot : keeper_name:string -> (Slack_app.bot_identity * string) option
(** Verified identity and bot token of exactly this [Open] Keeper app, read
    atomically. Never expose to status readers. *)

val keeper_bot_for :
  keeper_name:string -> (Slack_app.bot_identity * string, Slack_app.token_error) result
(** As {!open_keeper_bot}, retaining the reason an app cannot be used. *)

val installation_is_current : keeper_name:string -> Slack_app.bot_identity -> bool
(** For reading facts about a conversation. The open app and workspace
    must still agree. For writes, {!permits_delivery} also checks the token. *)

val watch_installations : (unit -> unit) -> 'a
(** Run until cancelled. Call the reader in this fiber when Keeper apps are
    added or removed, their open app or workspace changes, or startup changes
    availability. Changes can coalesce. A reconnect of the same open app or a
    new list of scopes needs no refresh. No reader runs on a socket writer. *)

type socket_status = Current | Rechecking | Displaced

val socket_status : keeper_name:string -> token:string -> team_id:string -> socket_status
(** Compare with the currently configured Keeper app in one snapshot.
    [Rechecking] requires the same token and no known workspace change.
    Only [Current] may submit work. Do not await a hello on this socket. *)

val permits_delivery :
  keeper_name:string -> token:string -> (app_workspace:string -> bool) -> bool
(** Check a pending delivery against the same Keeper's still-current
    verified token. The caller decides using the installation workspace.
    A token rotation prevents a write through the previous installation. *)

val bot_token_for : keeper_name:string -> (string, Slack_app.token_error) result
(** The bot token a Keeper writes with (RFC a-keeper-has-its-own-slack-app
    §3.8): its own app's once [hello] opened it. Never in a status reader's
    view. *)

val await_delivery_token :
  keeper_name:string ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  (string, Slack_app.token_error) result
(** For an admitted Slack continuation only. {!bot_token_for}, but it
    waits for discovery or verification for at most the Slack request
    deadline. An expired wait returns [App_verifying]. Returns immediately
    on startup failure, a missing or refused app file, or closure.
    Interactive calls keep using the nonblocking {!bot_token_for}. *)

val verification_pending : keeper_name:string -> bool
(** An in-memory check for discovery or verification still in progress.
    A disabled, closed or missing app has a decision and does not wait. *)

type verification = App_ready | App_unavailable | Verification_timed_out

val await_verified_app :
  keeper_name:string ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  timeout_sec:float option ->
  verification
(** Wait only during discovery or a new hello. The Slack request limit
    bounds the wait even if human approval has no deadline. [App_ready]
    only means a bot is open. Recheck the original registration, token
    and sender before using it. Keep this wait outside socket handlers,
    registry locks and cancellation protection. *)

val keeper_app_problems : unit -> string list
(** The folder problems, then one line per Keeper app file that did not
    start or whose app closed, by Keeper name (RFC
    a-keeper-has-its-own-slack-app §3.3). No token is in them. *)

val closed_by_other : keeper_name:string -> Slack_app.identity_rejection option
(** [Some reason] when another app's [hello] closed this Keeper app. The
    socket loop asks before each input it takes (RFC §3.3 step 6). *)

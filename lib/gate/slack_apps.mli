(** What each running Slack app's gateway has learned: its connection phase,
    the bot identity from [auth.test], its workspace id, the scopes Slack
    granted its bot token, and its startup error
    (RFC a-keeper-has-its-own-slack-app §3.2, §3.3).

    In-memory only, so every app starts each process with no entry. An app
    with no entry reads as not started: disconnected, no bot identity, no
    workspace, no startup error. Status readers may run on another domain, so
    the table is one [Atomic] holding an immutable map.

    Each value has one setter, and the setter tells the Slack connector's
    readers ({!Gate_connector_announce.changed}) when the value changed.
    Writers cannot change a value without that announcement. *)

type entry = private {
  connection : Slack_gateway_state.connection_state;
  ready : Channel_gate_connector.ready_info option;
  workspace_id : string option;
  startup_error : string option;
  granted_scopes : string list option;
      (** The scopes Slack named for the bot token when the app last opened
          ({!Slack_rest_client.auth_test_ok.granted_scopes}). [None] until
          then, or when the answer had no [x-oauth-scopes] header. *)
}

val find : Slack_app.t -> entry

val set_connection : Slack_app.t -> Slack_gateway_state.connection_state -> unit
(** Announces when the connection moves to another phase
    ({!Slack_gateway_state.same_phase}). Must not yield: the socket loop calls
    it inside the state-machine step that moved the connection.

    A Keeper app's entry follows: [Failed reason] closes it with that reason,
    and an [Open] app is [connected] only while the socket is [Connected].
    [Closed] is never overwritten. *)

val set_ready : Slack_app.t -> Channel_gate_connector.ready_info -> unit
(** Always announces: a new [ready_at] is a change. *)

val set_workspace_id : Slack_app.t -> string option -> unit
(** Announces when the value differs from the stored one. *)

val set_startup_error : Slack_app.t -> string option -> unit
(** Announces when the value differs from the stored one. *)

val set_granted_scopes : Slack_app.t -> string list option -> unit
(** Announces when the value differs from the stored one. The shared app
    clears it with [None] when it starts to open. A Keeper app needs no clear:
    {!upsert_keeper_app} and {!begin_keeper_app_load} drop its entry before it
    opens. Either way a new token never shows the old token's scopes. *)

val reset_shared_app : unit -> unit
(** Atomically clear the shared app's live socket observation ([connection],
    [ready], [workspace_id], [granted_scopes]), [shared_app_id], and
    [shared_opened] while
    preserving any recorded [startup_error] and all dedicated Keeper apps,
    then announce ({!Gate_connector_announce.changed}). Called when shared
    credentials are rotated/deleted or the Slack connector is disabled so
    stale bot/app identity never blocks a Keeper app or lingers in status. *)

(** {1 A Keeper's own app} (RFC a-keeper-has-its-own-slack-app §3.1–§3.3) *)

val apps_dir : base_path:string -> string
(** [<base>/.masc/connectors/slack/apps]: the server-only app files. *)

val app_file : base_path:string -> keeper_name:string -> string
(** [<apps_dir>/<safe_filename keeper>.toml], the name rule of
    [ssh/redaction]. *)

(** What an app file became when the server started. A starting app keeps
    its bot token for {!bot_token_for}; it starts {!Slack_app.Verifying}. *)
type keeper_start =
  | Not_starting of Slack_app.not_started
  | Starting of { bot_token : string }

(** What reading the app folder found beside each Keeper's file (RFC
    a-keeper-has-its-own-slack-app §3.1). *)
type folder_problem =
  | Folder_unread of string
      (** The Keeper names or the folder could not be read; no Keeper app
          starts. *)
  | Stray_file of string  (** A file named for no Keeper. *)

val begin_keeper_app_load : unit -> unit
(** Mark discovery pending before installing owner executors. Until
    {!set_keeper_apps}, even a missing entry has no known route. *)

val set_keeper_apps : folder_problems:folder_problem list -> (string * keeper_start) list -> unit
(** Once, when the server starts, by Keeper name. Replaces every Keeper entry
    and the folder problems, and announces. *)

val upsert_keeper_app : keeper_name:string -> keeper_start -> unit
(** Atomically insert or replace [keeper_name]'s entry (starting
    {!Slack_app.Verifying} for [Starting]), clear any stale connection,
    workspace, ready info or startup error for that app, and announce
    ({!Gate_connector_announce.changed}). *)

val remove_keeper_app : keeper_name:string -> unit
(** Atomically remove [keeper_name]'s own-app entry and its socket
    observation, returning the Keeper to {!Slack_app.Shared_rows}, and
    announce when an entry was present. *)

val duplicate_bot_token_owner :
  ?except_keeper:string -> bot_token:string -> unit -> Slack_app.t option
(** [Some (Keeper_app { keeper_name })] when another started Keeper app
    (other than [except_keeper]) holds [bot_token] in memory; [None]
    otherwise. Never returns or logs any token value. *)

val discovery_pending : unit -> bool
(** [true] while the Slack connector is enabled, {!begin_keeper_app_load}
    has not yet been settled by {!set_keeper_apps}, and the shared gateway has
    no recorded startup error. Callers outside the delivery-wait path use this
    to avoid treating an undiscovered Keeper as {!Slack_app.Shared_rows}. *)

val keeper_app : keeper_name:string -> Slack_app.keeper_app_entry option
(** [None] when the Keeper had no app file at startup. *)

val keeper_route : keeper_name:string -> Slack_app.keeper_route
(** [Own_app] exactly when the entry is [Started _]. *)

type keeper_route_status =
  | Discovery_pending
  | Route of Slack_app.keeper_route

val keeper_route_status : keeper_name:string -> keeper_route_status
(** Atomic single-snapshot read of discovery status and {!keeper_route} for
    [keeper_name]. *)

val claim_keeper_hello :
  keeper_name:string ->
  bot:Slack_app.bot_identity ->
  app_id:string option ->
  (unit, Slack_app.identity_rejection) result
(** A Keeper app received [hello] naming [app_id]. In one update, in order:
    no app id is [Hello_without_app_id]; an app id other than
    [bot.bot_app_id] is [App_id_mismatch]; the shared app's app id is
    [Same_app_as Shared]; another open Keeper app's app id is [Same_app_as]
    that app, and that app closes too. A rejection closes this app; otherwise
    it is [Open { bot; connected = true }]. An app another app already closed
    returns that reason. An entry that is [Not_started], [Closed (Rejected _ | Gateway_unavailable)]
    or missing is left alone and returns [Ok ()]: no gateway runs for it, and
    nothing is delivered for an app that is not [Open]. *)

val claim_shared_hello : app_id:string option -> unit
(** The shared app received [hello]: record its app id, and close every open
    Keeper app with the same app id ([Same_app_as Shared]). The shared app
    itself never closes. *)

val bot_of_another_app : Slack_app.t -> user_id:string -> bool
(** Whether [user_id] is the bot of an app other than this one: the shared
    app's bot once its [auth.test] answered, or an [Open] Keeper app's bot
    (RFC a-keeper-has-its-own-slack-app §3.5). *)

val keeper_name_of_bot_user_id : user_id:string -> string option
(** The Keeper whose [Open] own app owns [user_id], if any (RFC
    a-keeper-has-its-own-slack-app §3.4 mention rewriting). *)

val connected_for_keeper : keeper_name:string -> bool
(** Whether the Slack app [keeper_name] reaches is currently connected: its
    own app when {!Slack_app.Own_app} (only once [Open]), else the shared
    app's socket (RFC a-keeper-has-its-own-slack-app §3.6). *)

(** One Keeper's own Slack app as read from {!snapshot} without tokens. *)
type keeper_app_snapshot = {
  keeper_name : string;
  entry : Slack_app.keeper_app_entry;
  gateway_state : Slack_gateway_state.connection_state;
  workspace_id : string option;
  granted_scopes : string list option;
}

(** One atomic observation of the shared Slack app, every Keeper app file,
    and any folder problems (RFC a-keeper-has-its-own-slack-app §3.9). *)
type apps_snapshot = {
  shared : entry;
  shared_opened : bool;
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
    atomically. No fallback to the shared app. Never expose to status readers. *)

val bot_token_for : keeper_name:string -> (string, Slack_app.token_error) result
(** The bot token a Keeper writes with (RFC a-keeper-has-its-own-slack-app
    §3.8): its own app's once [hello] opened it, the shared [SLACK_BOT_TOKEN]
    for a {!Slack_app.Shared_rows} Keeper. Never in a status reader's view. *)

val await_delivery_token :
  keeper_name:string ->
  shared_target:(unit -> (string option, Channel_gate_binding_store.binding_store_error) result) ->
  (string, Slack_app.token_error) result
(** For an admitted Slack continuation only. Suspends while discovery or
    verification is pending. Returns immediately on startup failure or
    closure. Only a shared reply consults [shared_target], and only after
    discovery. The current binding must still name this Keeper. Interactive
    calls keep using the nonblocking {!bot_token_for}. *)

val route_token :
  keeper_name:string ->
  (Slack_app.keeper_route * string, Slack_app.token_error) result
(** Atomic single-snapshot read of the Keeper's current route and the bot
    token belonging to that route. A caller that chose its destination through
    {!Channel_gate_slack_state.of_keeper} asks {!token_for_chosen_route}
    instead, so token selection cannot silently cross between
    {!Slack_app.Own_app} and {!Slack_app.Shared_rows}. *)

type chosen_route_error =
  | Token_unavailable of Slack_app.token_error  (** {!route_token} gave no token. *)
  | Route_changed
      (** The Keeper's route is no longer the one its target was chosen under. *)

val token_for_chosen_route :
  keeper_name:string ->
  chosen:Slack_app.keeper_route ->
  (string, chosen_route_error) result
(** The bot token for a Slack target chosen under [chosen] by
    {!Channel_gate_slack_state.of_keeper}, read as {!route_token} reads it.
    The target and the token come from two readings, and an app file added or
    removed between them ({!upsert_keeper_app}, {!remove_keeper_app}) changes
    the route. The target would then go out with the other app's bot token, so
    [Route_changed] refuses it. *)

val chosen_route_error_to_string : chosen_route_error -> string

val keeper_app_problems : unit -> string list
(** The folder problems, then one line per Keeper app file that did not
    start or whose app closed, by Keeper name (RFC
    a-keeper-has-its-own-slack-app §3.3). No token is in them. *)

val workspace_id_for : keeper_name:string -> string option
(** The workspace of the app a Keeper reaches: its own app's, or the shared
    app's for a {!Slack_app.Shared_rows} Keeper. *)

val open_workspace_ids : unit -> string list
(** The workspaces of the shared app and of every open Keeper app, sorted,
    without repeats. *)

val closed_by_other : Slack_app.t -> Slack_app.identity_rejection option
(** [Some reason] when another app's [hello] closed this Keeper app. The
    socket loop asks before each input it takes (RFC §3.3 step 6). Always
    [None] for the shared app. *)

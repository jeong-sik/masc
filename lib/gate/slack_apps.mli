(** What each running Slack app's gateway has learned: its connection phase,
    the bot identity from [auth.test], its workspace id and its startup error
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

(** {1 A Keeper's own app} (RFC a-keeper-has-its-own-slack-app §3.1–§3.3) *)

val apps_dir : base_path:string -> string
(** [<base>/.masc/connectors/slack/apps]: the server-only app files. *)

val app_file : base_path:string -> keeper_name:string -> string
(** [<apps_dir>/<safe_filename keeper>.toml], the name rule of
    [ssh/redaction]. *)

val set_keeper_apps : (string * Slack_app.keeper_app_entry) list -> unit
(** Once, when the server starts: what each app file became, by Keeper name.
    Replaces every Keeper entry and announces. *)

val keeper_app : keeper_name:string -> Slack_app.keeper_app_entry option
(** [None] when the Keeper had no app file at startup. *)

val keeper_route : keeper_name:string -> Slack_app.keeper_route
(** [Own_app] exactly when the entry is [Started _]. *)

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
    returns that reason. An entry that is [Not_started], [Closed (Rejected _)]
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

val closed_by_other : Slack_app.t -> Slack_app.identity_rejection option
(** [Some reason] when another app's [hello] closed this Keeper app. The
    socket loop asks before each input it takes (RFC §3.3 step 6). Always
    [None] for the shared app. *)

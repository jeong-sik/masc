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
    it inside the state-machine step that moved the connection. *)

val set_ready : Slack_app.t -> Channel_gate_connector.ready_info -> unit
(** Always announces: a new [ready_at] is a change. *)

val set_workspace_id : Slack_app.t -> string option -> unit
(** Announces when the value differs from the stored one. *)

val set_startup_error : Slack_app.t -> string option -> unit
(** Announces when the value differs from the stored one. *)

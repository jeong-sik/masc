(** Channel_gate_slack_state — Slack in-process connector state.

    Implements {!Channel_gate_connector.STATUS} so it can be registered at
    server startup via
    [Channel_gate_connector.register (module Channel_gate_slack_state)]. Slack
    keeps no binding rows: every Keeper speaks through its own app
    ({!Slack_apps}), and the connector's status is drawn from those apps.
    Status captures the effective runtime trigger policy on each read,
    including while disconnected; transport lifecycle is reported
    separately. *)

include Channel_gate_connector.STATUS

(** {1 In-process gateway support} *)

(** How a Keeper reaches Slack, decided from its {!Slack_apps} entry (RFC
    a-keeper-has-its-own-slack-app §3.6). *)
type reach =
  | Through_own_app of { team_id : string }
  | Unreachable of Slack_app.unreachable

val of_keeper : keeper_name:string -> reach
(** While app discovery is pending every Keeper is
    [Unreachable App_verifying]; afterwards a Keeper without an app file is
    [Unreachable No_app_file]. *)

val record_startup_error : string -> unit
val clear_startup_error : unit -> unit
(** Record/clear a fail-closed gateway bootstrap error. [status_json] exposes a
    recorded error as [config_state = invalid] instead of presenting an invalid
    configuration as an ordinary disconnected connector. *)

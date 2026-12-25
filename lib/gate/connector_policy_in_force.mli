(** The trigger policy each messenger gateway judges by: which inbound messages
    start a turn. The value is [trigger_policy] of the connector's runtime.toml
    table, taken when its gateway starts and at each committed text after that.

    It lives below the root masc library, so a connector's observations and its
    gateway read one value, also while the connector is off. *)

val discord : unit -> Discord_gateway_state.trigger_policy
val slack : unit -> Slack_gateway_state.trigger_policy

val set_discord : Discord_gateway_state.trigger_policy -> unit
(** A policy other than the one in force is announced through
    {!Gate_connector_announce.changed}. *)

val set_slack : Slack_gateway_state.trigger_policy -> unit
(** Announced the same way. *)

(** The production judgment and host of a Slack guest's message (RFC
    a-keeper-answers-its-slack-guests §3.2 steps 2 and 4, §3.3): what the
    runner gives {!Server_slack_guest_message.deps} outside tests. *)

(** The sender gate's judgment of the same writer at the same place, read
    now ({!Slack_sender_access.decide} under the access the process
    published). Only the exact original invitation still admits a guest. What
    it turns away is refused with the gate's own notice
    ({!Server_slack_sender_gate.verdict}). An unavailable Keeper app, an uncertain zone, and a process
    that published no access, are {!Server_slack_guest_message.Undecided}:
    nothing could be judged now. *)
val recheck : Keeper_slack_guest_inbox_line.received -> Server_slack_guest_message.recheck

(** The Keeper of [engine_name] as its turns tell Person and Operator Keepers
    apart, from one {!Runtime_account_access.engine_keeper_admission}
    snapshot; the route its turns enter on; and its instructions, the
    persisted meta with the profile laid over it. *)
val resolve_host
  :  state:Mcp_server.server_state
  -> engine_name:string
  -> (Server_slack_guest_message.host, Server_slack_guest_message.host_failure) result

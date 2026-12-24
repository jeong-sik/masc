(** The Slack app a gateway serves, and whether it may still act for its Keeper. *)

(** The app a gateway serves: a Keeper's own app (RFC
    a-keeper-has-its-own-slack-app §3.3, §3.4). Every event it receives is
    that Keeper's, and it calls Slack with its own bot token. [team_id] is
    the workspace its [auth.test] named at start. *)
type gateway_app = { keeper_name : string; team_id : string; bot_token : string }

val ingress_refusal : string -> ('a, Slack_gateway_state.ingress_refusal) result

val same_installation : gateway_app -> (unit -> bool) -> unit -> bool

val installation_current : gateway_app -> unit -> bool

val refusal_notice : gateway_app -> unit -> bool

val from_current_socket :
  app:gateway_app ->
  (unit -> (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result) ->
  (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result
(** Reject a displaced socket before its event can consume a code, including
    when the installation changed during a sender lookup. A pending
    verification of the same app returns a retryable refusal immediately. *)

val current_control_app : gateway_app -> event_team_id:string option -> bool

val control_authority :
  gateway_app -> event_team_id:string option -> sender_team_id:string option ->
  user_id:string -> unit -> (bool * string option * bool, string) result

val admit_control :
  gateway_app -> event_team_id:string option -> sender_team_id:string option ->
  user_id:string -> unit -> (bool, string) result

val private_follow_up :
  gateway_app -> sender_team_id:string option -> user_id:string ->
  (operator_keeper:bool -> Connector_laws.delivery) -> unit -> bool

val receiver_team :
  gateway_app -> event_team_id:string option -> gateway_team_id:string option -> string option

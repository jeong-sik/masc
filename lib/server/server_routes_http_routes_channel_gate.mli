(** HTTP routes under [/api/v1/gate]: an inbound message from an external
    channel, one connector's status, bindings, switches and credentials, the
    Keeper Slack apps, a Keeper's sandbox logs and shims, and the Keeper
    roster the native clients read. *)

val add_routes :
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  Http_server_eio.Router.t ->
  Http_server_eio.Router.t

val add_routes_with :
  slack_app_token_check:Server_slack_app_token_check.slack ->
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  Http_server_eio.Router.t ->
  Http_server_eio.Router.t
(** {!add_routes} with the Slack that the Keeper-app save route asks before
    it changes anything, given by the caller. {!add_routes} passes {!Server_slack_app_token_check.slack_api}. *)

val with_slack_apps_crud_lock : (unit -> 'a) -> 'a
(** Held while a Slack app file is judged and written. *)

val with_discord_config_crud_lock : (unit -> 'a) -> 'a
val with_telegram_config_crud_lock : (unit -> 'a) -> 'a

val resolve_connector_status_name : ?name:string -> unit -> string option

val http_status_of_outbound : Channel_gate.outbound_message -> Httpun.Status.t
(** What [POST /api/v1/gate/message] answers an accepted message with: 202
    while its turn is still to come, 200 once there is a reply or an end. *)

val http_status_of_gate_error : Channel_gate.gate_error -> Httpun.Status.t

module Gate_roster_for_testing : sig
  val add_route :
    read_candle:(base_path:string -> Candle_observe.t) ->
    sw:Eio.Switch.t ->
    clock:float Eio.Time.clock_ty Eio.Resource.t ->
    Http_server_eio.Router.t -> Http_server_eio.Router.t
end

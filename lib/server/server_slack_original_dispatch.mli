(** Hands a recorded message to its Keeper's queue once, or proves an earlier delivery of it. *)

val guest_place :
  app:Server_slack_gateway_app.gateway_app ->
  conversation:Slack_gateway_state.conversation_kind option -> event_team_id:string option ->
  gateway_team_id:string option -> channel_id:string -> Masc.Slack_sender_access.place

val admission_current :
  ?writer:Server_slack_keeper_queue_entry.writer -> app:Server_slack_gateway_app.gateway_app ->
  user_id:string -> channel_id:string -> team_id:string option ->
  event_team_id:string option -> Server_slack_original_messages.message_admission ->
  (bool, Slack_gateway_state.ingress_refusal) result

val finish_original :
  app:Server_slack_gateway_app.gateway_app -> writer:Server_slack_keeper_queue_entry.writer ->
  registration:string option -> bot_user_id:string option -> deliver:(unit -> unit) option ->
  ingress:Connector_ingress_lane.t ->
  dispatch_for_delivery:(Masc.Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn) ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> base_dir:string ->
  team_id:string option -> event_team_id:string option -> channel_id:string ->
  thread_ts:string option -> ts:string -> user_id:string -> sender_team_id:string option ->
  Masc.Keeper_external_attention.item ->
  (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result

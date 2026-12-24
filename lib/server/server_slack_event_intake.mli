(** Decides what one Slack event is, a turn, an observation or a control, and who may send it. *)

val submit_event :
  app:Server_slack_gateway_app.gateway_app -> ?prior_join:string option ->
  ?deliver:(unit -> unit) -> ?team_id:string -> ?user_directory:Slack_user_directory.t ->
  ?bot_user_id:string -> context_cache:Slack_context_cache.t ->
  ?approval_registry:Masc.Keeper_tool_approval_registry.t ->
  ?approval_late_store:Masc.Keeper_late_approval.t ->
  ?approval_operator_keeper_authorized:bool ->
  ?edit_message:(channel_id:string -> ts:string -> text:string -> blocks:Yojson.Safe.t list -> (unit, string) result) ->
  ?post_ephemeral:(authorize:(unit -> bool) -> channel_id:string -> user_id:string -> ?thread_ts:string -> text:string -> unit -> (unit, string) result) ->
  ?reaction_reads:Server_slack_reaction_turn.reads -> Connector_ingress_lane.t ->
  dispatch_for_delivery:(Masc.Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn) ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> base_dir:string ->
  Slack_gateway_state.slack_event ->
  (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result

val submit_ambient_event :
  app:Server_slack_gateway_app.gateway_app -> ?team_id:string ->
  ?user_directory:Slack_user_directory.t -> ?bot_user_id:string -> context_cache:'a ->
  Connector_ingress_lane.t ->
  dispatch_for_delivery:(Masc.Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn) ->
  clock:_ Eio.Time.clock -> base_dir:string -> Slack_gateway_state.slack_event ->
  (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result

val submit_thread_message :
  app:Server_slack_gateway_app.gateway_app -> ?deliver:(unit -> unit) -> ?team_id:string ->
  ?user_directory:Slack_user_directory.t -> ?bot_user_id:string ->
  context_cache:Slack_context_cache.t ->
  ?post_ephemeral:(authorize:(unit -> bool) -> channel_id:string -> user_id:string -> ?thread_ts:string -> text:string -> unit -> (unit, string) result) ->
  Connector_ingress_lane.t ->
  dispatch_for_delivery:(Masc.Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn) ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> base_dir:string ->
  Slack_gateway_state.slack_event ->
  (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result

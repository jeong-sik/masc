(** What a person presses in Slack: stop, a question's answer, and a held tool call's approval. *)

val stop_agent_session :
  app:Server_slack_gateway_app.gateway_app -> base_dir:string -> user_id:string ->
  sender_team_id:string -> registration:string -> authorize:(unit -> (bool, string) result) ->
  channel_id:string -> thread_ts:string -> pressed_at:string ->
  (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result

val default_edit_message :
  app:Server_slack_gateway_app.gateway_app -> authorize:(unit -> bool) ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> channel_id:string -> ts:string ->
  text:string -> blocks:Yojson.Safe.t list -> (unit, string) result

val default_post_ephemeral :
  app:Server_slack_gateway_app.gateway_app -> authorize:(unit -> bool) ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> channel_id:string -> user_id:string ->
  ?thread_ts:string -> text:string -> unit -> (unit, Slack_rest_client.error) result

val question_notice :
  app:Server_slack_gateway_app.gateway_app ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?post_ephemeral:(authorize:(unit -> bool) -> channel_id:string -> user_id:string -> ?thread_ts:string -> text:string -> unit -> (unit, Slack_rest_client.error) result) ->
  ?authorize:(unit -> bool) -> Slack_ask_choice.press -> Masc.Keeper_ask_interaction.outcome ->
  unit

val after_question_ack :
  app:Server_slack_gateway_app.gateway_app -> bot_user_id:string option ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?post_ephemeral:(authorize:(unit -> bool) -> channel_id:string -> user_id:string -> ?thread_ts:string -> text:string -> unit -> (unit, Slack_rest_client.error) result) ->
  (Slack_gateway_state.slack_event -> (Slack_gateway_state.ingress_receipt, 'a) result) ->
  Slack_gateway_state.slack_event -> (Slack_gateway_state.ingress_receipt, 'a) result
(** A Slack question already had its envelope acknowledged. A host failure
    can only send a private, unconfirmed notice. Never repeat the admission. *)

val handle_tool_approval_action :
  app:Server_slack_gateway_app.gateway_app -> ingress:Connector_ingress_lane.t ->
  clock:_ Eio.Time.clock -> base_dir:string -> user_team_id:string option ->
  approval_registry:Masc.Keeper_tool_approval_registry.t ->
  approval_late_store:Masc.Keeper_late_approval.t -> presser:Slack_tool_approval.presser ->
  operator_keeper_authorized:bool ->
  owner_registration:(unit -> (string option, string) result) ->
  edit_message:((unit -> bool) -> channel_id:string -> ts:string -> text:string -> blocks:Yojson.Safe.t list -> (unit, 'a) result) ->
  post_ephemeral:((unit -> bool) -> channel_id:string -> user_id:string -> ?thread_ts:string -> text:string -> unit -> (unit, Slack_rest_client.error) result) ->
  notice_authorized:(unit -> bool) -> channel_id:string -> message_ts:string ->
  thread_ts:string option -> user_id:string -> keeper_name:string -> approval_id:string ->
  decision:Slack_tool_approval.decision ->
  (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result

val tell_sender :
  notice_history:Slack_context_cache.t option -> ingress:Connector_ingress_lane.t ->
  post_ephemeral:(channel_id:string -> user_id:string -> ?thread_ts:string -> text:string -> unit -> (unit, Slack_rest_client.error) result) ->
  keeper_name:string -> channel_id:string -> thread_ts:string option -> event_id:string ->
  user_id:string -> after_notice:(unit -> unit) -> string -> unit

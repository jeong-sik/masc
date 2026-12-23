(** Hands a recorded message to its Keeper's queue once, or proves an earlier delivery of it. *)

val guest_place : app:Server_slack_gateway_app.gateway_app -> conversation:Slack_gateway_state.conversation_kind option -> event_team_id:String.t option -> gateway_team_id:String.t option -> channel_id:string -> Masc.Slack_sender_access.place

val admission_current : ?writer:Server_slack_keeper_queue_entry.writer -> app:Server_slack_gateway_app.gateway_app -> user_id:string -> channel_id:string -> team_id:String.t option -> event_team_id:String.t option -> Server_slack_original_messages.message_admission -> (bool, Slack_gateway_state.ingress_refusal) result

val finish_original : app:Server_slack_gateway_app.gateway_app -> writer:Server_slack_keeper_queue_entry.writer -> registration:String.t option -> bot_user_id:string option -> deliver:(unit -> unit) option -> ingress:Connector_ingress_lane.t -> dispatch_for_delivery:(Masc.Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn) -> clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> base_dir:string -> team_id:String.t option -> event_team_id:String.t option -> channel_id:String.t -> thread_ts:String.t option -> ts:String.t -> user_id:String.t -> sender_team_id:String.t option -> Masc.Keeper_external_attention.item -> (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result

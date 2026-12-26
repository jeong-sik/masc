(** The first record of a Slack message or reaction, and what is read back from it when Slack sends the event again. *)

type original_route = Slack_message_admission.route =
  | Triggered_route
  | Ambient_route
  | Owner_mention_route

val original_route :
  Masc.Keeper_external_attention.item ->
  (Masc.Slack_message_admission.route, Slack_gateway_state.ingress_refusal) result

val metadata_opt : string -> string option -> (string * string) list

val metadata_bool : string -> bool -> (string * string) list

val resolve_channel_name :
  writer:Server_slack_keeper_queue_entry.writer ->
  clock:_ Eio.Time.clock -> base_dir:string -> app:Server_slack_gateway_app.gateway_app ->
  channel_id:string -> string option

val slack_attention_key : channel_id:string -> ts:string -> string

type message_admission =
  { conversation : Slack_gateway_state.conversation_kind option
  ; registration : string option
  ; is_app_mention : bool
  ; sender_team_id : string option
  ; viewing_context : string option
  }

val admission_metadata :
  app:Server_slack_gateway_app.gateway_app -> message_admission -> (string * string) list

val read_admission :
  app:Server_slack_gateway_app.gateway_app -> sender_team_id:string option ->
  (string * string) list ->
  (message_admission option, Slack_gateway_state.ingress_refusal) result

val record_external_attention :
  admission:(string * string) list -> activity_team_id:string option -> base_dir:string ->
  keeper_name:string -> team_id:string option -> channel_id:string ->
  channel_name:string option -> thread_ts:string option -> ts:string -> user_id:string ->
  user_name:string option -> content:string -> authored_text:string -> text:string ->
  files:Slack_gateway_state.inbound_file list -> mentions_bot:bool -> route:string ->
  urgency:Masc.Keeper_external_attention.urgency ->
  (Masc.Keeper_external_attention.item, string) result
(** The durable attention producer of both the triggered and ambient lanes. *)

val record_reaction_attention :
  admission:(string * string) list -> activity_team_id:string option -> base_dir:string ->
  keeper_name:string -> team_id:string option -> channel_name:string option ->
  root_ts:string -> user_name:string option -> content:string ->
  urgency:Masc.Keeper_external_attention.urgency -> Server_slack_reaction_turn.t ->
  (Masc.Keeper_external_attention.item, string) result

val restore_original_source :
  app:Server_slack_gateway_app.gateway_app -> team_id:string option ->
  event_team_id:string option -> channel_id:string -> thread_ts:string option -> ts:string ->
  user_id:string -> sender_team_id:string option -> Masc.Keeper_external_attention.item ->
  ((string option * string option) * bool * message_admission option, Slack_gateway_state.ingress_refusal) result

val ambient_delivery_key :
  Masc.Keeper_external_attention.item ->
  (Keeper_chat_delivery_identity.delivery_key, Slack_gateway_state.ingress_refusal) result

val observe_original :
  base_dir:string -> app:Server_slack_gateway_app.gateway_app -> registration:string option ->
  keeper_name:string -> conversation:Slack_gateway_state.conversation_kind option ->
  team_id:string option -> channel_id:string -> ts:string -> user_id:string ->
  answer_user_id:string -> answer_thread_ts:string option -> sender_team_id:string option ->
  Masc.Keeper_external_attention.item ->
  (Server_connector_attention_delivery.delivered option, Slack_gateway_state.ingress_refusal) result

val finish_ambient_original :
  base_dir:string -> app:Server_slack_gateway_app.gateway_app -> registration:string option ->
  keeper_name:string -> conversation:Slack_gateway_state.conversation_kind option ->
  team_id:string option -> channel_id:string -> thread_ts:string option -> ts:string ->
  user_id:string -> sender_team_id:string option -> Masc.Keeper_external_attention.item ->
  (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result

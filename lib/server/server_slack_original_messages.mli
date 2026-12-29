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

type channel_label

val prepare_channel_name :
  writer:Server_slack_keeper_queue_entry.writer ->
  conversation:Slack_gateway_state.conversation_kind option ->
  base_dir:string -> app:Server_slack_gateway_app.gateway_app -> channel_id:string ->
  read:(unit -> Slack_rest_client.conversation_info_ok option) -> channel_label
(** Only an unnamed channel on an owner's message or reaction needs [read].
    A one-to-one DM or app Home can keep a local label without a Slack read. *)

val remember_channel_name : channel_label -> string option
(** Commit the label after checking the original registration. No Slack I/O. *)

val resolve_channel_name :
  writer:Server_slack_keeper_queue_entry.writer ->
  conversation:Slack_gateway_state.conversation_kind option ->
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

val read_admission :
  app:Server_slack_gateway_app.gateway_app -> sender_team_id:string option ->
  (string * string) list ->
  (message_admission, Slack_gateway_state.ingress_refusal) result

val record_external_attention :
  bot_id:Authz_types.Slack_bot_id.t option ->
  app:Server_slack_gateway_app.gateway_app -> admission:message_admission -> base_dir:string ->
  channel_id:string ->
  channel_name:string option -> thread_ts:string option -> ts:string -> user_id:string ->
  user_name:string option -> reading:Server_slack_names.reading ->
  files:Slack_gateway_state.inbound_file list -> mentions_bot:bool -> route:string ->
  urgency:Masc.Keeper_external_attention.urgency ->
  (Masc.Keeper_external_attention.item, string) result
(** The durable attention producer of both the triggered and ambient lanes.
    Bot mentions share a reservation per Keeper, workspace and thread. A
    different message in that thread returns the first original. A separate
    timestamp-only receipt can explain that decision in the timeline. *)

type message_context =
  { mentions : Masc.Keeper_external_attention.named_mention list
  ; secondary : bool option
  ; bot_id : Authz_types.Slack_bot_id.t option
  }

type context_error =
  | Attention_unavailable of Masc.Keeper_external_attention.read_error
  | Inconsistent_origin

type message_origin =
  { channel_id : string
  ; ts : string
  ; team_id : string option
  ; user_id : string
  }

val with_recorded_contexts :
  base_path:string -> keeper_name:string -> ('a * message_origin option) list ->
  (('a * message_context option) list, context_error) result
(** Match a turn's inputs to their originals in one attention read. Keep
    order and check every supplied origin, even for repeated message IDs.
    No Slack message IDs means no read. An absent original supplies [None].
    A conflicting origin or an unreadable log fails the entire lookup. *)

val recorded_message_context :
  base_path:string -> keeper_name:string -> channel_id:string -> ts:string ->
  team_id:string option -> user_id:string ->
  (message_context option, context_error) result
(** One read of the addressed original. Only an absent record is [Ok None].
    A conflicting sender, workspace or bot marker cannot supply authorship. *)

val record_reaction_attention :
  app:Server_slack_gateway_app.gateway_app -> admission:message_admission -> base_dir:string ->
  channel_name:string option ->
  root_ts:string -> user_name:string option -> content:string ->
  urgency:Masc.Keeper_external_attention.urgency -> Server_slack_reaction_turn.t ->
  (Masc.Keeper_external_attention.item, string) result

val restore_original_source :
  app:Server_slack_gateway_app.gateway_app ->
  event_team_id:string option -> channel_id:string -> thread_ts:string option -> ts:string ->
  user_id:string -> sender_team_id:string option -> Masc.Keeper_external_attention.item ->
  (string option * bool * message_admission, Slack_gateway_state.ingress_refusal) result
(** The channel name, whether the message mentioned the bot, and the admission
    saved with the first observation. *)

val ambient_delivery_key :
  Masc.Keeper_external_attention.item ->
  (Keeper_chat_delivery_identity.delivery_key, Slack_gateway_state.ingress_refusal) result

val observe_original :
  base_dir:string -> app:Server_slack_gateway_app.gateway_app -> registration:string option ->
  conversation:Slack_gateway_state.conversation_kind option ->
  channel_id:string -> ts:string -> user_id:string ->
  answer_user_id:string -> answer_thread_ts:string option -> sender_team_id:string option ->
  Masc.Keeper_external_attention.item ->
  (Server_connector_attention_delivery.delivered option, Slack_gateway_state.ingress_refusal) result

val finish_ambient_original :
  base_dir:string -> app:Server_slack_gateway_app.gateway_app -> registration:string option ->
  conversation:Slack_gateway_state.conversation_kind option ->
  channel_id:string -> thread_ts:string option -> ts:string ->
  user_id:string -> sender_team_id:string option -> Masc.Keeper_external_attention.item ->
  (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result

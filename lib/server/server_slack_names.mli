(** Names in a Slack event: the writer and their workspace, mentions, channels, and user groups. *)

val resolved_user_name :
  ?user_directory:Slack_user_directory.t -> team_id:string option ->
  user_id:string -> string option -> string option

val resolve_event_identity :
  ?user_directory:Slack_user_directory.t -> Slack_gateway_state.slack_event ->
  Slack_gateway_state.slack_event
(** Inbound identity rendering (issue #28376): the author display label,
    applied by both submit lanes. [<@U…>] mentions are rendered later,
    where the bot's own mention is named as the app's Keeper (issue
    #28401). *)

type reading =
  { authored_text : string  (** What the writer typed, without blocks or files. *)
  ; written_text : string  (** What the message shows in Slack. *)
  ; content : string  (** [written_text] with a line per file: what the Keeper reads. *)
  ; has_secondary_content : bool  (** Whether the rendered message includes secondary attachments. *)
  ; named_mentions : Masc.Keeper_external_attention.named_mention list
      (** Whom the message mentions by a name in [content], apart from the
          app's own bot. A mention nobody could name keeps its id there. *)
  }

val read_message :
  app:Server_slack_gateway_app.gateway_app -> base_dir:string ->
  writer:Server_slack_keeper_queue_entry.writer -> ?user_directory:Slack_user_directory.t ->
  ?bot_user_id:string -> blocks:Slack_block_text.t ->
  files:Slack_gateway_state.inbound_file list -> string -> reading
(** A message's wire text, blocks and files as both lanes record them. *)

val remember_resolved_names :
  base_dir:string -> Slack_gateway_state.slack_event -> Slack_gateway_state.slack_event

type sender_lookup =
  | Message of { channel_id : string; ts : string }
  | Listed_bot_mention of { channel_id : string; ts : string; bot_id : Authz_types.Slack_bot_id.t }
  | Session_stop

type sender_profile =
  | Verified_person of { team_id : string; info : Slack_rest_client.user_info_ok }
  | No_person of Slack_gateway_state.ignored_reason

val sender_profile :
  diagnostic:(string -> string) -> Slack_user_directory.lookup_result ->
  (sender_profile, Slack_rest_client.error) result
(** Keep the person's workspace and the verified profile together. A
    reaction uses that very profile for its label. A different account
    cannot supply either field. Transport errors stay retryable. *)

val lookup_sender_team :
  clock:_ Eio.Time.clock -> user_directory:Slack_user_directory.t option ->
  keeper_name:string -> source:sender_lookup -> user_id:string ->
  (string option, Slack_gateway_state.ingress_refusal) result
(** A listed bot needs a matching Slack user, bot id and explicit bot
    profile. A person or a control cannot borrow a bot's workspace. *)

val with_sender_team :
  clock:_ Eio.Time.clock -> keeper_name:string -> ?user_directory:Slack_user_directory.t ->
  Slack_gateway_state.slack_event ->
  (Slack_gateway_state.slack_event -> ('a, Slack_gateway_state.ingress_refusal) result) ->
  ('a, Slack_gateway_state.ingress_refusal) result
(** A person's message or mention that names no writer's workspace gets
    the one [users.info] names (#60466). Every socket event passes it
    before its path. A failed or late answer is a retryable refusal; a
    bot, an answer without the workspace and an absent directory leave
    the event as it came. The callback runs inside this message's read
    deadline. A display lookup can only use the time still available. *)

val channel_before_ack :
  clock:_ Eio.Time.clock -> (timeout_sec:float -> 'a) -> 'a option
(** Start a channel lookup only if some time remains. The HTTP request
    and the watcher both receive the remaining time. *)

val user_directory :
  sw:Eio.Switch.t -> clock:_ Eio.Time.clock ->
  fetch:(user_id:string -> Slack_user_directory.profile_result) ->
  Slack_user_directory.t
(** Each opening owns its profiles and outstanding reads until its switch
    closes. An event's deadline only ends the wait for that event. *)

type mention_channels

val mention_directory : mention_channels -> Masc.Keeper_slack_channel_names.directory
(** The directory captured by this socket, including after an app replacement. *)

val mention_channels :
  sw:Eio.Switch.t -> directory:Masc.Keeper_slack_channel_names.directory ->
  fetch:(channel_id:string ->
    (Slack_rest_client.conversation_info_ok, Slack_rest_client.error) result) ->
  mention_channels
(** Lookups belong to this app opening. No event, writer or admission
    accompanies a read that finishes after the socket stops waiting. *)

val verify_mention_channel :
  clock:_ Eio.Time.clock -> keeper_name:string -> team_id:string -> channel_id:string ->
  mention_channels -> (bool, Slack_rest_client.error) result option
(** A known channel needs no Web API call. On a miss the event waits only
    for its remaining read time. [None] leaves the event for redelivery. *)

val open_directories :
  sw:Eio.Switch.t -> base_dir:string -> keeper_name:string ->
  checked:Server_slack_open_call.checked_bot ->
  fetch_page:(types:Slack_rest_client.conversation_type -> cursor:string option ->
    (Slack_rest_client.users_conversations_ok, Slack_rest_client.error) result) ->
  fetch_groups:(unit -> (Slack_rest_client.usergroup list, Slack_rest_client.error) result) ->
  Masc.Keeper_slack_channel_names.directory
(** On app open, fetch only the directories covered by the verified bot
    token's grants. A missing header skips these optional reads. The local
    channel cache still has the lifetime of the app's switch. *)

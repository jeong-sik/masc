(** Decides what one Slack event is, a turn, an observation or a control, and who may send it. *)

val submit_event :
  app:Server_slack_gateway_app.gateway_app -> ?prior_join:string option ->
  ?deliver:(unit -> unit) -> ?user_directory:Slack_user_directory.t ->
  ?bot_user_id:string -> context_cache:Slack_context_cache.t ->
  ?approval_registry:Masc.Keeper_tool_approval_registry.t ->
  ?approval_late_store:Masc.Keeper_late_approval.t ->
  ?approval_operator_keeper_authorized:bool ->
  ?edit_message:(channel_id:string -> ts:string -> text:string -> blocks:Yojson.Safe.t list -> (unit, string) result) ->
  ?post_ephemeral:(authorize:(unit -> bool) -> channel_id:string -> user_id:string -> ?thread_ts:string -> text:string -> unit -> (unit, string) result) ->
  ?read_mention_channel:(timeout_sec:float -> channel_id:string ->
    (Slack_rest_client.conversation_info_ok, Slack_rest_client.error) result) ->
  ?reaction_reads:Server_slack_reaction_turn.reads -> Connector_ingress_lane.t ->
  dispatch_for_delivery:(Masc.Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn) ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> base_dir:string ->
  Slack_gateway_state.slack_event ->
  (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result

val submit_ambient_event :
  app:Server_slack_gateway_app.gateway_app ->
  ?user_directory:Slack_user_directory.t -> ?bot_user_id:string ->
  Connector_ingress_lane.t ->
  dispatch_for_delivery:(Masc.Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn) ->
  clock:_ Eio.Time.clock -> base_dir:string -> Slack_gateway_state.slack_event ->
  (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result
(** An event that wakes no turn. A person's message is on disk for the Keeper
    to read later before the answer is [Ok]. A bot's message and an
    observational event are ignored. *)

val submit_thread_message :
  app:Server_slack_gateway_app.gateway_app -> ?deliver:(unit -> unit) ->
  ?user_directory:Slack_user_directory.t -> ?bot_user_id:string ->
  context_cache:Slack_context_cache.t ->
  ?post_ephemeral:(authorize:(unit -> bool) -> channel_id:string -> user_id:string -> ?thread_ts:string -> text:string -> unit -> (unit, string) result) ->
  Connector_ingress_lane.t ->
  dispatch_for_delivery:(Masc.Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn) ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> base_dir:string ->
  Slack_gateway_state.slack_event ->
  (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result
(** A person's channel thread reply the trigger policy left to the host:
    a turn in a thread the Keeper joined under the current registration.
    Each invitation has its own registration.
    Other replies are ambient. [post_ephemeral] catches
    what the writer is told, as in {!submit_event}. *)

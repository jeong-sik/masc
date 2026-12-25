(** Records a Slack event for its Keeper: the queue entry, the receipt mark, and the suggested prompts. *)

type accepted_inbound =
  { channel_id : string
  ; message_ts : string
  ; keeper_name : string
  ; reaction_target : Server_slack_turn_reactions.target option
  ; operation_id : string
  }

val effective_team_id :
  app:Server_slack_gateway_app.gateway_app -> event_team_id:string option ->
  gateway_team_id:string option -> string option

val viewing_context_metadata : string option -> (string * string) list

val slack_file_refs :
  Masc.Keeper_external_attention.item ->
  Masc.Keeper_chat_operation_payload.connector_attachment list

val mark_receipt :
  app:Server_slack_gateway_app.gateway_app ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> base_dir:string -> accepted_inbound ->
  unit

val record_event :
  app:Server_slack_gateway_app.gateway_app -> writer:Server_slack_keeper_queue_entry.writer ->
  registration:string option -> render:(string -> string) ->
  context_cache:Slack_context_cache.t -> clock:_ Eio.Time.clock -> base_dir:string ->
  team_id:string option -> Slack_gateway_state.slack_event ->
  (Masc.Keeper_external_attention.item, string) result option

val operation_receipt :
  keeper_name:string -> operation_id:string ->
  (Channel_gate.outbound_message, Channel_gate.gate_error) result ->
  (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result

(** Records a Slack event for its Keeper: the queue entry, the receipt mark, and the suggested prompts. *)

type accepted_inbound =
  { channel_id : string
  ; message_ts : string
  ; keeper_name : string
  ; reaction_target : Server_slack_turn_reactions.target option
  ; operation_id : string
  }

val viewing_context_metadata : string option -> (string * string) list

val slack_file_refs :
  Masc.Keeper_external_attention.item ->
  Masc.Keeper_chat_operation_payload.connector_attachment list

val mark_receipt :
  app:Server_slack_gateway_app.gateway_app ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> base_dir:string -> accepted_inbound ->
  unit

type recording =
  | Original of Masc.Keeper_external_attention.item
  | Recording_failed of string
  | Ignored of Slack_gateway_state.ignored_reason

val record_event :
  app:Server_slack_gateway_app.gateway_app -> writer:Server_slack_keeper_queue_entry.writer ->
  registration:string option ->
  read:
    (blocks:Slack_block_text.t -> files:Slack_gateway_state.inbound_file list -> string ->
     Server_slack_names.reading) ->
  context_cache:Slack_context_cache.t -> clock:_ Eio.Time.clock -> base_dir:string ->
  Slack_gateway_state.slack_event ->
  recording

val operation_receipt :
  keeper_name:string -> operation_id:string ->
  (Channel_gate.outbound_message, Channel_gate.gate_error) result ->
  (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result

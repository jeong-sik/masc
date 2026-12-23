(** Records a Slack event for its Keeper: the queue entry, the receipt mark, and the suggested prompts. *)

type accepted_inbound =
  { channel_id : string
  ; message_ts : string
  ; keeper_name : string
  ; reaction_target : Server_slack_turn_reactions.target option
  ; operation_id : string
  }

val effective_team_id : app:Server_slack_gateway_app.gateway_app -> event_team_id:string option -> gateway_team_id:string option -> string option

val viewing_context_metadata : 'a option -> (string * 'a) list

val suggested_prompts_for_keeper : keeper_name:string -> context_entities:Slack_gateway_state.app_context_entity list -> current_task_id:string option -> board_interests:string list -> string * Slack_chat_stream.suggested_prompt list

val schedule_suggested_prompts : app:Server_slack_gateway_app.gateway_app -> authorize:(unit -> bool) -> ?set_suggested_prompts:(token:string -> channel_id:string -> title:string option -> prompts:Slack_chat_stream.suggested_prompt list -> (unit, Slack_chat_stream.error) result) -> ingress:Connector_ingress_lane.t -> clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> base_dir:string -> channel_id:string -> keeper_name:string -> context_entities:Slack_gateway_state.app_context_entity list -> unit -> unit

val slack_file_refs : Masc.Keeper_external_attention.item -> Masc.Keeper_chat_operation_payload.connector_attachment list

val mark_receipt : app:Server_slack_gateway_app.gateway_app -> clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> base_dir:string -> accepted_inbound -> unit

val record_event : app:Server_slack_gateway_app.gateway_app -> writer:Server_slack_keeper_queue_entry.writer -> registration:string option -> context_cache:Slack_context_cache.t -> clock:[> float Eio.Time.clock_ty ] Eio.Time.clock -> base_dir:string -> team_id:string option -> Slack_gateway_state.slack_event -> (Masc.Keeper_external_attention.item, string) result option

val operation_receipt : keeper_name:String.t -> operation_id:String.t -> (Channel_gate.outbound_message, Channel_gate.gate_error) result -> (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result

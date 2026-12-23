(** What an ACP turn says it used, and what its session holds after it. *)

val api_usage_of_acp_usage : driver:Runtime_acp_protocol.driver -> Runtime_acp_protocol.usage -> Agent_core.Types.api_usage

val reported_cache_usage_of_acp_usage : Runtime_acp_protocol.usage -> Agent_core.Types.reported_cache_usage

val usage_is_nonzero : Agent_core.Types.api_usage -> bool

val usage_scope_of_driver : Runtime_acp_protocol.driver -> Runtime_usage_scope.t

val client_usage_report : driver:Runtime_acp_protocol.driver -> official_turn:int -> response_id:string -> model:string -> conversation_id:string -> position:Keeper_usage_resolution.cumulative_position -> vendor_total_tokens:int option -> Runtime_acp_protocol.usage -> Keeper_client_usage_report.t option

val log_usage_source : keeper_name:string -> turn_id:string -> Runtime_acp_client.usage_source -> unit

val effective_context_used : Runtime_acp_protocol.usage -> int option

val held_context_of_usage : Runtime_acp_protocol.usage -> Runtime_observation.request_context option

val stop_reason_of_acp_stop_reason : Runtime_acp_protocol.stop_reason -> Agent_core.Types.stop_reason

val provider_turn_identity : session_id:string -> turn_count:int -> string

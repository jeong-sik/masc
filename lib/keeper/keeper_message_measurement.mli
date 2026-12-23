(** Measures messages in the durable and the wire encoding, once for equal copies and off the main domain. *)

val memoize_message_measurement : (Agent_core.Types.message -> 'a) -> Agent_core.Types.message -> 'a

val history_measurement : Keeper_message_measurement_memo.encoder

val offload_model_input_cpu : (unit -> 'a) -> 'a

val declared_request_reserve_bytes : system_prompt:string -> tools:Agent_core.Tool.t list -> int

val memoize_wire_message : Agent_core.History.media_store -> Agent_core.Types.message -> (Llm_provider.Types.message, Agent_core.History.media_error) result

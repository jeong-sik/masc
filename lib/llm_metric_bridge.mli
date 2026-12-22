(** Otel_metric_store-backed bridge for AGENT_CORE [Llm_provider.Metrics.t].

    The process-wide sink is installed early during server bootstrap so AGENT_CORE
    provider callbacks update the in-process metric store. The store is then
    exported through the OTel metrics bridge. *)

val emit_http_status
  :  provider:string
  -> model_id:string
  -> status:int
  -> unit

(** Missing provider identity stays unknown, regardless of earlier requests. *)
val emit_request_latency
  :  ?provider:string
  -> model_id:string
  -> latency_ms:int
  -> unit
  -> unit

val emit_cache_hit : model_id:string -> unit

(** Compatibility entry point for errors without a provider. Use
    [(make_sink ()).on_error] to record a known provider. *)
val emit_error
  :  model_id:string
  -> message:string
  -> reason:Llm_provider.Metrics.error_reason
  -> unit

(** A reported zero is a token sample. Invalid directions are omitted independently. *)
val emit_token_usage
  :  provider:string
  -> model_id:string
  -> input_tokens:int
  -> output_tokens:int
  -> unit

(** A self-contained inference event. [model_id] labels the request.
    Nothing is inferred from an earlier call in the same trace. *)
val emit_usage_details
  :  ?input_tokens:int
  -> ?output_tokens:int
  -> ?cache_creation_input_tokens:int
  -> ?cache_read_input_tokens:int
  -> ?reasoning_output_tokens:int
  -> ?request_stream:bool
  -> ?response_model:string
  -> ?finish_reason:string
  -> provider:string
  -> model_id:string
  -> unit
  -> unit

(** Supplement a Keeper turn without creating a second provider operation
    or substituting the runtime label for an observed request model. *)
val emit_keeper_turn_details
  :  ?reasoning_output_tokens:int
  -> finish_reason:string
  -> unit
  -> unit

val emit_streaming_first_chunk
  :  provider:string
  -> model_id:string
  -> ttfrc_ms:float
  -> unit

val emit_streaming_chunk
  :  provider:string
  -> model_id:string
  -> chunk_index:int
  -> inter_chunk_ms:float
  -> unit

val make_sink : unit -> Llm_provider.Metrics.t
val install : unit -> unit

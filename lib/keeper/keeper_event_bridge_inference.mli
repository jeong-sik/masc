val inference_provider_bucket : provider:string -> string

val observe_inference_telemetry :
  prompt_tokens:int option ->
  completion_tokens:int option ->
  prompt_ms:float option ->
  decode_ms:float option ->
  decode_tok_s:float option ->
  unit

val observe_inference_cost :
  provider:string -> float option -> unit

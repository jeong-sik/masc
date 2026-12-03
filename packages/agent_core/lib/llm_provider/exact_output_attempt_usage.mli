val parse :
  ?generation_dispatch:Generation_dispatch.attempt ->
  ?http_status:int ->
  http_codec:Provider_http_codec.t -> provider_kind:Provider_config.provider_kind -> string ->
  ((Types.api_response * Types.api_usage option) * Backend_openai_responses.lifecycle_observation option,
   Http_client.http_error * Backend_openai_responses.lifecycle_observation option * Types.api_usage option) result
(** Parse once. The answer follows its codec's compatibility rules. Its visit
    receives a meter only from an unambiguous, non-negative input/output pair. *)

let unauthorized = 401

let final_request ~stream ~admitted_body ~config ~messages ~tools =
  match admitted_body with
  | None ->
    let open Result.Syntax in
    let* () = Complete_common.validate_all config in
    Complete_common.serialize_final_http_request_unadmitted
      ~stream
      ~config
      ~messages
      ~tools
  | Some body
    when Bool.equal stream (Prepared_completion_request.admitted_body_stream body) ->
    Ok (Prepared_completion_request.admitted_body_request body)
  | Some _ ->
    Error
      (Http_error.AcceptRejected
         { reason =
             (if stream
              then "sync admitted body cannot be dispatched through the streaming path"
              else "streaming admitted body cannot be dispatched through the sync path")
         })
;;

let not_sent ~admitted_body answer =
  match admitted_body with
  | Some body ->
    Completion_outcome.after_serialization
      ~request:(Prepared_completion_request.admitted_body_request body)
      answer
  | None -> Completion_outcome.before_serialization answer
;;

let wire_observation ~stream ~capture_id ~request_wire_observer ~config ~messages request =
  let observed = ref false in
  fun () ->
    if not !observed
    then (
      observed := true;
      (* An admitted body and a body serialized here are observed the same way:
         these bytes, under this request's capture_id. *)
      Complete_common.observe_pre_dispatch_serialization
        ?request_wire_observer
        ~messages
        (Complete_common.serialization_observation ~capture_id ~config ~stream request))
;;

let max_response_bytes (config : Provider_config.t) =
  let caps, _ = Provider_config.resolve_request_capabilities config in
  if Option.is_some config.output_media || Capabilities.supports_image_output caps
  then Api_common.max_image_response_body
  else Api_common.max_response_body
;;

let content_inline_reasoning config =
  match Provider_config.capabilities_for_config_model config with
  | Some caps -> caps.Capabilities.content_inline_reasoning
  | None -> Capabilities.No_content_inline_reasoning
;;

type credential =
  { config : Provider_config.t
  ; mutable auth_headers : (string * string) list
  }

let read_auth_headers config =
  Result.map_error
    (fun reason -> Http_error.AcceptRejected { reason })
    (Provider_config.resolve_auth_headers config)
;;

let credential config =
  Result.map (fun auth_headers -> { config; auth_headers }) (read_auth_headers config)
;;

let read_again credential =
  Result.map
    (fun auth_headers -> credential.auth_headers <- auth_headers)
    (read_auth_headers credential.config)
;;

let request_headers { config; auth_headers } ~body =
  let declared = Provider_config.effective_request_headers config in
  let declared =
    match config.kind with
    | Provider_config.Anthropic -> Backend_anthropic.request_headers ~body declared
    | Kimi | OpenAI_compat | Ollama | Gemini | Glm -> declared
  in
  declared @ auth_headers
;;

type t =
  { cached_prefix : bool
  ; may_renew : bool
  ; first : bool
  }

let may_send_again attempt ~status =
  (attempt.cached_prefix && not (Http_client.is_success_status status))
  || (attempt.may_renew && status = unauthorized)
;;

let is_last attempt = (not attempt.cached_prefix) && not attempt.may_renew

let after_unauthorized attempt credential ~status =
  let config = credential.config in
  if attempt.may_renew
     && status = unauthorized
     && Provider_config.invalidate_credential config
  then
    Some
      (Result.map
         (fun () ->
            Diag.warn
              "completion_attempt"
              "HTTP 401 from %s (model=%s); invalidated cached refreshable credential and \
               retrying once"
              (Provider_registry.provider_name_of_config config)
              config.model_id;
            { attempt with may_renew = false; first = false })
         (read_again credential))
  else None
;;

let shorter a b =
  match a, b with
  | Some a, Some b -> Some (Float.min a b)
  | (Some _ as bound), None | None, bound -> bound
;;

(* The cached prefix this call may name, created now when there is none yet. *)
let explicit_cache
      ~net
      ?clock
      ?connection_cache
      ~remaining
      ~on_auth_invalidated
      ~messages
      ~tools
      { config; auth_headers }
      (request : Complete_common.serialized_http_request)
  =
  let resolve ttl_s =
    match Backend_gemini.extract_cacheable_prefix_result ~config ~messages ~tools () with
    | Error reason ->
      Diag.warn
        "gemini_context_cache"
        "skipping explicit cachedContents for model=%s (%s); falling back to implicit \
         caching"
        config.model_id
        reason;
      None
    | Ok prefix ->
      (match remaining () with
       | Error `Spent -> None
       | Ok remaining_s ->
         Gemini_context_cache.resolve_or_create
           ~net
           ?clock
           ?timeout_s:
             (Option.bind clock (fun _ -> shorter config.connect_timeout_s remaining_s))
           ?connection_cache
           ~on_auth_invalidated
           ~config
           ~auth_headers
           ~ttl_s
           ~prefix
           ())
  in
  match request.http_codec with
  | Provider_http_codec.Gemini_generate_content ->
    Option.bind (Gemini_context_cache.explicit_cache_ttl_if_enabled ~config) resolve
  | Anthropic_messages | Openai_chat | Openai_responses | Ollama_chat | Glm_chat -> None
;;

let in_order
      ~net
      ?clock
      ?connection_cache
      ~stream
      ~remaining
      ~error_of
      ~refused
      ~messages
      ~tools
      credential
      request
      send
  =
  let config = credential.config in
  let plain =
    { cached_prefix = false
    ; may_renew = Provider_config.can_invalidate_credential config
    ; first = true
    }
  in
  let answered request answer = Completion_outcome.after_serialization ~request answer in
  let auth_invalidated = ref false in
  match
    explicit_cache
      ~net
      ?clock
      ?connection_cache
      ~remaining
      ~on_auth_invalidated:(fun () -> auth_invalidated := true)
      ~messages
      ~tools
      credential
      request
  with
  | None when !auth_invalidated ->
    (* Creating the cached prefix already met the 401 and dropped the
       credential: the one renewal of this call is spent here. *)
    answered
      request
      (match read_again credential with
       | Ok () -> send { plain with may_renew = false } request
       | Error error -> refused error)
  | None -> answered request (send plain request)
  | Some handle ->
    (match
       Complete_common.serialize_gemini_cached_http_request
         ~stream
         ~cached_content:handle.resource_name
         ~config
         ~messages
         ~tools
     with
     | Error _ -> answered request (send plain request)
     | Ok cached_request ->
       let answer = send { plain with cached_prefix = true } cached_request in
       (match error_of answer with
        | Some error when Gemini_context_cache.is_cached_content_error error ->
          Gemini_context_cache.invalidate ~key:handle.key;
          Diag.warn
            "gemini_context_cache"
            "stale cachedContent %s rejected for model=%s; retrying with implicit caching"
            handle.resource_name
            config.model_id;
          answered
            request
            (send { cached_prefix = false; may_renew = false; first = false } request)
        | Some _ | None -> answered cached_request answer))
;;

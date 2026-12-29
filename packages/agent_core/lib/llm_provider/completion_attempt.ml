let unauthorized = 401

let final_request ~stream ~admitted_body ~config ~messages ~tools =
  match admitted_body with
  | None ->
    let open Result.Syntax in
    let* () = Complete_common.validate_all config in
    Complete_common.serialize_http_request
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

(* The request that names an explicit cached prefix, and what to do without it. *)
type cached_prefix =
  { handle : Gemini_context_cache.handle
  ; plain : Complete_common.serialized_http_request
  ; confirm_refusal : unit -> bool
  }

type t =
  { request : Complete_common.serialized_http_request
  ; cached_prefix : cached_prefix option
  ; may_renew : bool
  ; first : bool
  }

let request attempt = attempt.request
let is_first attempt = attempt.first

let may_send_again attempt ~status =
  (Option.is_some attempt.cached_prefix && not (Http_client.is_success_status status))
  || (attempt.may_renew && status = unauthorized)
;;

let is_last attempt = Option.is_none attempt.cached_prefix && not attempt.may_renew

type next =
  | Decided
  | Send_again of t
  | Credential_unreadable of Http_error.http_error

let is_unauthorized = function
  | Http_error.HttpError { code; _ } -> code = unauthorized
  | Http_error.NetworkError _
  | Http_error.Connect_failed _
  | Http_error.TimeoutError _
  | Http_error.AcceptRejected _
  | Http_error.ProviderTerminal _
  | Http_error.ProviderFailure _ -> false
;;

let after_refusal attempt credential refusal =
  let config = credential.config in
  if attempt.may_renew
     && is_unauthorized refusal
     && Provider_config.invalidate_credential config
  then (
    match read_again credential with
    | Error error -> Credential_unreadable error
    | Ok () ->
      Diag.warn
        "completion_attempt"
        "HTTP 401 from %s (model=%s); invalidated cached refreshable credential and \
         retrying once"
        (Provider_config.string_of_provider_kind config.kind)
        config.model_id;
      Send_again { attempt with may_renew = false; first = false })
  else (
    match attempt.cached_prefix with
    | None -> Decided
    | Some { handle; plain; confirm_refusal } ->
      let retry evidence =
        Diag.warn
          "gemini_context_cache"
          "cachedContent %s rejected for model=%s, retrying with implicit caching"
          evidence config.model_id;
        Send_again
          { request = plain; cached_prefix = None; may_renew = false; first = false }
      in
      match Gemini_context_cache.classify_refusal ~handle refusal with
      | Resource_rejected ->
        Gemini_context_cache.invalidate handle;
        retry "resource"
      | Check_resource ->
        if confirm_refusal ()
        then (
          Gemini_context_cache.invalidate handle;
          retry "resource lookup")
        else Decided
      | Field_rejected -> retry "request field"
      | Unattributed -> Decided)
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
    match Backend_gemini.extract_cacheable_prefix ~config ~messages ~tools () with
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
         let timeout_s =
           Option.bind clock (fun _ ->
             Deadline_window.shorter config.connect_timeout_s remaining_s)
         in
         Gemini_context_cache.resolve_or_create
           ~net
           ?clock
           ?timeout_s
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

let first
      ~net
      ?clock
      ?connection_cache
      ~stream
      ~remaining
      ~messages
      ~tools
      credential
      request
  =
  let config = credential.config in
  let plain =
    { request
    ; cached_prefix = None
    ; may_renew = Provider_config.can_invalidate_credential config
    ; first = true
    }
  in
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
    Result.map (fun () -> { plain with may_renew = false }) (read_again credential)
  | None -> Ok plain
  | Some handle ->
    (match
       Complete_common.serialize_gemini_cached_http_request
         ~stream
         ~cached_content:handle.resource_name
         ~config
         ~messages
         ~tools
     with
     | Error _ -> Ok plain
     | Ok cached ->
       let confirm_refusal () =
         match remaining () with
         | Error `Spent -> false
         | Ok remaining_s ->
           let timeout_s =
             Option.bind clock (fun _ ->
               Deadline_window.shorter config.connect_timeout_s remaining_s)
           in
           Gemini_context_cache.confirm_refusal
             ~net ?clock ?timeout_s ?connection_cache ~config
             ~auth_headers:credential.auth_headers handle
       in
       let cached_prefix = Some { handle; plain = request; confirm_refusal } in
       Ok { plain with request = cached; cached_prefix })
;;

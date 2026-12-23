open Result.Syntax

(** HTTP client for LLM provider endpoints.

    Wraps Eio + cohttp-eio with TLS. All network and HTTP-level errors
    are captured as {!http_error} so callers do not need [try/with].

    Each synchronous request without a [connection_cache] creates a one-shot
    client and explicitly closes the underlying TCP connection as soon as the
    response body is fully consumed. With a cache, connections are bound to
    the cache's switch and reused until eviction or switch release.

    @since 0.45.0 *)

let is_success_status status = status >= 200 && status < 300

type 'clock explicit_deadline =
  | Unbounded
  | Bounded of 'clock * float

let resolve_explicit_deadline ~operation ~parameter ~clock ~timeout_s =
  match timeout_s with
  | None -> Ok Unbounded
  | Some seconds when (not (Float.is_finite seconds)) || Float.compare seconds 0.0 <= 0 ->
    Error
      (Http_error.AcceptRejected
         { reason =
             Printf.sprintf
               "%s: %s must be finite and greater than zero, got %.17g"
               operation
               parameter
               seconds
         })
  | Some seconds ->
    (match clock with
     | Some clock -> Ok (Bounded (clock, seconds))
     | None ->
       Error
         (Http_error.AcceptRejected
            { reason =
                Printf.sprintf
                  "%s: %s was supplied without the clock required to enforce it"
                  operation
                  parameter
            }))
;;

let with_explicit_deadline deadline f =
  match deadline with
  | Unbounded -> f ()
  | Bounded (clock, timeout_s) ->
    (match Under_deadline.run clock timeout_s f with
     | Ok answer -> answer
     | Error `Timeout -> raise Eio.Time.Timeout)
;;

let%test "explicit deadline: clock alone remains unbounded" =
  match
    resolve_explicit_deadline
      ~operation:"test"
      ~parameter:"timeout_s"
      ~clock:(Some ())
      ~timeout_s:None
  with
  | Ok Unbounded -> true
  | Ok (Bounded _) | Error _ -> false
;;

let%test "explicit deadline: timeout without clock is rejected" =
  match
    resolve_explicit_deadline
      ~operation:"test"
      ~parameter:"timeout_s"
      ~clock:None
      ~timeout_s:(Some 1.0)
  with
  | Error (Http_error.AcceptRejected _) -> true
  | Ok _
  | Error
      ( Http_error.HttpError _
      | Http_error.NetworkError _
      | Http_error.Connect_failed _
      | Http_error.TimeoutError _
      | Http_error.ProviderTerminal _
      | Http_error.ProviderFailure _ ) -> false
;;

(* ── Public API ────────────────────────────────────────────── *)

type one_dispatch_phase =
  | Before_dispatch
  | Dispatch_started
  | Response_received

type raw_sync_response =
  { status : int
  ; body : string
  ; retry_after_header : float option
  ; content_type : string option
  ; rate_limit_headers : Http_response_headers.rate_limit_headers option
  }

type validated_sync_request =
  { origin : Http_request_url.validated_uri
  ; header : Http.Header.t
  ; body : string
  }

type sync_transport_receipt =
  { response : raw_sync_response
  ; body_receipt : Http_error.refusal_body
  ; response_header_evidence : Http_response_headers.response_header_evidence
  }

let prepare_sync_request ~url ~headers ~body =
  let* origin = Http_request_url.parse_uri url in
  let* header =
    try Ok (Http.Header.of_list headers) with
    | Invalid_argument reason -> Error (Http_error.AcceptRejected { reason })
  in
  Ok { origin; header; body }
;;

let%test "prepare_sync_request rejects missing host before dispatch" =
  match prepare_sync_request ~url:"http:///v1/messages" ~headers:[] ~body:"{}" with
  | Error (Http_error.NetworkError { kind = Http_error.Unknown; _ }) -> true
  | Ok _
  | Error
      ( Http_error.HttpError _
      | Http_error.NetworkError
          { message = _
          ; kind =
              ( Http_error.Connection_refused
              | Http_error.Dns_failure
              | Http_error.Unreachable
              | Http_error.Tls_error
              | Http_error.Timeout
              | Http_error.Local_resource_exhaustion
              | Http_error.Connection_reset
              | Http_error.End_of_file )
          }
      | Http_error.Connect_failed _
      | Http_error.TimeoutError _
      | Http_error.AcceptRejected _
      | Http_error.ProviderTerminal _
      | Http_error.ProviderFailure _ ) -> false
;;

let%test "prepare_sync_request rejects unsupported schemes before dispatch" =
  match prepare_sync_request ~url:"ftp://example.com/v1" ~headers:[] ~body:"{}" with
  | Error (Http_error.NetworkError { kind = Http_error.Unknown; _ }) -> true
  | Ok _
  | Error
      ( Http_error.HttpError _
      | Http_error.NetworkError
          { message = _
          ; kind =
              ( Http_error.Connection_refused
              | Http_error.Dns_failure
              | Http_error.Unreachable
              | Http_error.Tls_error
              | Http_error.Timeout
              | Http_error.Local_resource_exhaustion
              | Http_error.Connection_reset
              | Http_error.End_of_file )
          }
      | Http_error.Connect_failed _
      | Http_error.TimeoutError _
      | Http_error.AcceptRejected _
      | Http_error.ProviderTerminal _
      | Http_error.ProviderFailure _ ) -> false
;;

let%test "Retry-After is captured once with explicit duplicate ambiguity" =
  let capture headers =
    headers |> Http.Header.of_list |> Http_response_headers.capture_response_header_evidence |> snd
  in
  let retry_after_header = capture [ "Retry-After", "7" ] in
  let response =
    { status = 429
    ; body = "rate limited"
    ; retry_after_header
    ; content_type = None
    ; rate_limit_headers = None
    }
  in
  let duplicate = capture [ "Retry-After", "7"; "retry-after", "8" ] in
  response.retry_after_header = Some 7.0
  && response.retry_after_header = retry_after_header
  && duplicate = None
;;

type post_sync_once_error =
  | Before_dispatch_error of Http_error.http_error
  | Dispatch_started_error of Http_error.http_error
  | Response_received_error of
      { status : int
      ; error : Http_error.http_error
      }

let add_connection_close headers = ("connection", "close") :: headers

let maybe_add_connection_close ?cache headers =
  match cache with
  | Some _ -> headers
  | None -> add_connection_close headers
;;

module Safe_cohttp_response_flow = struct
  let min_chunk_read_len = 65_536

  type t =
    { source : [ `Flow | `R ] Eio.Resource.t
    ; reusable_buf : Cstruct.t
    ; mutable rem_off : int
    ; mutable rem_len : int
    }

  let create (source : [> Eio.Flow.source_ty ] Eio.Resource.t) =
    { source = (source :> [ `Flow | `R ] Eio.Resource.t)
    ; reusable_buf = Cstruct.create min_chunk_read_len
    ; rem_off = 0
    ; rem_len = 0
    }
  ;;

  let read_methods = []

  let single_read t dst =
    let dst_len = Cstruct.length dst in
    if dst_len = 0
    then 0
    else if t.rem_len > 0
    then (
      let to_copy = min t.rem_len dst_len in
      Cstruct.blit t.reusable_buf t.rem_off dst 0 to_copy;
      t.rem_off <- t.rem_off + to_copy;
      t.rem_len <- t.rem_len - to_copy;
      to_copy)
    else (
      t.rem_off <- 0;
      if dst_len >= min_chunk_read_len
      then (
        let count = Eio.Flow.single_read t.source dst in
        if count <= 0 then raise End_of_file else count)
      else (
        let count = Eio.Flow.single_read t.source t.reusable_buf in
        if count <= 0
        then raise End_of_file
        else (
          let to_copy = min count dst_len in
          Cstruct.blit t.reusable_buf 0 dst 0 to_copy;
          t.rem_off <- to_copy;
          t.rem_len <- count - to_copy;
          to_copy)))
  ;;
end

let safe_cohttp_response_flow (source : [> Eio.Flow.source_ty ] Eio.Resource.t)
  : [> Eio.Flow.source_ty ] Eio.Resource.t
  =
  let state = Safe_cohttp_response_flow.create source in
  let operations =
    Eio.Resource.handler
      (Eio.Resource.bindings (Eio.Flow.Pi.source (module Safe_cohttp_response_flow)))
  in
  Eio.Resource.T (state, operations)
;;

(* Whether [body], read to where cohttp ended it, reached the end its
   response's framing declares. cohttp ends a body at the peer's close as it
   does at the framing's end, so the end is checked here (RFC 9112 §8). A
   Content-Length body is complete at its declared length. A chunked body
   that ends at its zero-sized chunk is read without meeting the transport's
   end of file, so one that met it was cut. A response that declares neither
   ends where the server closes the connection (RFC 9112 §6.3 rule 8): the
   close is its end. *)
let body_reached_its_end ~response ~transport_eof_seen body =
  match Cohttp.Response.has_body response, Cohttp.Response.encoding response with
  | `No, (Http.Transfer.Fixed _ | Http.Transfer.Chunked | Http.Transfer.Unknown) -> true
  | (`Yes | `Unknown), Http.Transfer.Fixed declared ->
    Int64.equal (Int64.of_int (String.length body)) declared
  | (`Yes | `Unknown), Http.Transfer.Chunked -> not !transport_eof_seen
  | (`Yes | `Unknown), Http.Transfer.Unknown -> true
;;

(* The whole body of [response]. A body the peer's close cut short is the
   peer's close, not an answer: what arrived of it is not returned. *)
let resolve_max_response_bytes ~operation = function
  | None -> Ok Api_common.max_response_body
  | Some limit when limit > 0 -> Ok limit
  | Some limit ->
    Error
      (Http_error.AcceptRejected
         { reason =
             Printf.sprintf
               "%s: max_response_bytes must be positive, got %d"
               operation
               limit
         })
;;

let read_response_body
      ?(max_response_bytes = Api_common.max_response_body)
      ~response
      ~transport_eof_seen
      resp_body
  =
  match
    let safe_body = safe_cohttp_response_flow resp_body in
    Eio.Buf_read.(of_flow ~max_size:max_response_bytes safe_body |> take_all)
  with
  | body when body_reached_its_end ~response ~transport_eof_seen body -> Ok body
  | body ->
    Error
      (Http_error.NetworkError
         { message =
             Printf.sprintf
               "the peer closed the connection %d bytes into a response body, before \
                the body's declared end"
               (String.length body)
         ; kind = Http_error.End_of_file
         })
  | exception Eio.Buf_read.Buffer_limit_exceeded ->
    Error
      (Http_error.ProviderFailure
         { kind = Http_error.Response_body_too_large { limit_bytes = max_response_bytes }
         ; message =
             Printf.sprintf
               "provider response exceeded %d bytes; connection closed without draining"
               max_response_bytes
         })
;;

let get_sync ?cache ?clock ?timeout_s ~sw ~net ~url ~headers () =
  let* deadline =
    resolve_explicit_deadline
      ~operation:"get_sync"
      ~parameter:"timeout_s"
      ~clock
      ~timeout_s
  in
  Http_error.catch_network (fun () ->
    let* origin = Http_request_url.parse_uri url in
    with_explicit_deadline deadline (fun () ->
      Http_connection.with_client ?cache ~sw ~net ~origin (fun ~sw ~transport_eof_seen client ->
        let hdr = Http.Header.of_list (maybe_add_connection_close ?cache headers) in
        let resp, resp_body =
          Cohttp_eio.Client.get ~sw client ~headers:hdr origin.Http_request_url.uri
        in
        let code = Cohttp.Response.status resp |> Cohttp.Code.code_of_status in
        let resp_headers = Cohttp.Response.headers resp in
        let* body_str =
          read_response_body ~response:resp ~transport_eof_seen resp_body
        in
        Ok
          ( { status = code
            ; body = body_str
            ; retry_after_header = Http_response_headers.retry_after_header_of_response_headers resp_headers
            ; content_type = Http_response_headers.content_type_of_response_headers resp_headers
            ; rate_limit_headers = Http_response_headers.rate_limit_headers_of_response_headers resp_headers
            }
          , Reuse_verdict.decide ~request_headers:hdr ~response:resp ~body:`Drained ))))
;;

(* This permission belongs to one invocation. It must not survive on a
   pooled connection, be reused by another call to the same endpoint or
   enter the serialized provider configuration. *)
let post_guard : (unit -> (unit, string) result) Eio.Fiber.key = Eio.Fiber.create_key ()

let with_post_guard guard run =
  let check = match Eio.Fiber.get post_guard with
    | None -> guard
    | Some outer -> (fun () -> let* () = outer () in guard ()) in
  Eio.Fiber.with_binding post_guard check run
;;

let check_post_guard () =
  match Eio.Fiber.get post_guard with
  | None -> Ok ()
  | exception Effect.Unhandled _ ->
    (* A stand-alone account journal can be used outside an Eio scope.
       Only the lookup can lack a handler. Exceptions in a guard escape. *)
    Ok ()
  | Some guard ->
    let* () = guard () in
    Eio.Fiber.check ();
    Ok ()
;;

let admit_post before_send =
  let* () = check_post_guard () |> Result.map_error (fun reason -> Http_error.AcceptRejected {reason}) in
  (* A successful shared claim cannot be returned without terminal
     evidence. Never make that claim for a locally refused request. *)
  match before_send with None -> Ok () | Some claim -> claim ()
;;

let post_sync ?cache ?clock ?timeout_s ?max_response_bytes ~sw ~net ~url ~headers ~body () =
  Http_request_observer.with_call ~mode:Synchronous ~body @@ fun observation ->
  let* max_response_bytes =
    resolve_max_response_bytes ~operation:"post_sync" max_response_bytes
  in
  let* deadline =
    resolve_explicit_deadline
      ~operation:"post_sync"
      ~parameter:"timeout_s"
      ~clock
      ~timeout_s
  in
  Http_error.catch_network (fun () ->
    let* origin = Http_request_url.parse_uri url in
    with_explicit_deadline deadline (fun () ->
      Http_connection.with_client ?cache ~sw ~net ~origin (fun ~sw ~transport_eof_seen client ->
        (* Explicitly set Content-Length to prevent chunked transfer encoding.
           Ollama's yyjson parser rejects chunked bodies with
           "Value looks like object, but can't find closing '}' symbol". *)
        let headers_with_length =
          ("content-length", string_of_int (String.length body))
          :: maybe_add_connection_close ?cache headers
        in
        let hdr = Http.Header.of_list headers_with_length in
        let* () = admit_post None in
        Http_request_observer.dispatch_entered observation;
        let resp, resp_body =
          Cohttp_eio.Client.post
            ~sw
            client
            ~headers:hdr
            ~body:(Cohttp_eio.Body.of_string body)
            origin.Http_request_url.uri
        in
        let code = Cohttp.Response.status resp |> Cohttp.Code.code_of_status in
        Http_request_observer.response_headers_received observation ~status:code;
        let resp_headers = Cohttp.Response.headers resp in
        let* body_str =
          read_response_body ~max_response_bytes ~response:resp ~transport_eof_seen resp_body
        in
        Http_client_diagnostics.profile_opaque_client_error
          ~url
          ~code
          ~resp_headers
          ~request_headers:headers_with_length
          ~request_body:body
          ~response_body:body_str;
        Ok
          ( { status = code
            ; body = body_str
            ; retry_after_header = Http_response_headers.retry_after_header_of_response_headers resp_headers
            ; content_type = Http_response_headers.content_type_of_response_headers resp_headers
            ; rate_limit_headers = Http_response_headers.rate_limit_headers_of_response_headers resp_headers
            }
          , Reuse_verdict.decide ~request_headers:hdr ~response:resp ~body:`Drained ))))
;;

(* The receipt [post_sync_once] returns for [error], read from how far the
   request got. A phase and status that cannot go together raise
   [Invalid_argument]. So does a [Connect_failed] after dispatch began: it
   comes only from a connection function, which ends before the request is
   dispatched (RFC #52028 §2.3). *)
let post_sync_once_receipt ~phase ~status error =
  match phase, status with
  | Before_dispatch, None -> Error (Before_dispatch_error error)
  | (Dispatch_started, None | Response_received, Some _)
    when Http_error.is_connect_failed error ->
    invalid_arg "Http_client.post_sync_once: a connect failure after dispatch started"
  | Dispatch_started, None -> Error (Dispatch_started_error error)
  | Response_received, Some status -> Error (Response_received_error { status; error })
  | Before_dispatch, Some _ | Dispatch_started, Some _ | Response_received, None ->
    invalid_arg "Http_client.post_sync_once: inconsistent receipt state"
;;

let%test "post_sync_once_receipt: Connect_failed before dispatch is Before_dispatch_error" =
  let error = Http_error.Connect_failed { message = "refused"; kind = Http_error.Connection_refused } in
  match post_sync_once_receipt ~phase:Before_dispatch ~status:None error with
  | Error (Before_dispatch_error carried) -> carried == error
  | Ok () | Error (Dispatch_started_error _ | Response_received_error _) -> false
;;

let%test "post_sync_once_receipt: Connect_failed after dispatch started is refused" =
  let error = Http_error.Connect_failed { message = "refused"; kind = Http_error.Connection_refused } in
  let refused phase status =
    match post_sync_once_receipt ~phase ~status error with
    | exception Invalid_argument _ -> true
    | Ok () | Error _ -> false
  in
  refused Dispatch_started None && refused Response_received (Some 200)
;;

let%test "post_sync_once_receipt: NetworkError after dispatch started stays a receipt" =
  let error = Http_error.NetworkError { message = "reset"; kind = Http_error.Connection_reset } in
  match post_sync_once_receipt ~phase:Dispatch_started ~status:None error with
  | Error (Dispatch_started_error carried) -> carried == error
  | Ok () | Error (Before_dispatch_error _ | Response_received_error _) -> false
;;

let post_sync_once_after_validation
      ?cache
      ?before_send
      ~connect_deadline
      ~body_deadline
      ?(max_response_bytes = Api_common.max_response_body)
      ~net
      ~(request : validated_sync_request)
      ()
  =
  Http_request_observer.with_call ~mode:Synchronous ~body:request.body @@ fun observation ->
  Eio.Switch.run
  @@ fun sw ->
  let { origin; header; body } = request in
  let phase = ref Before_dispatch in
  let status = ref None in
  let connection = ref None in
  let wire = Request_wire.create () in
  let transport_eof_seen = Request_wire.eof_seen wire in
  let fail error = post_sync_once_receipt ~phase:!phase ~status:!status error in
  let end_request_connection verdict =
    match !connection with
    | None -> ()
    | Some conn ->
      connection := None;
      (try Eio.Cancel.protect (fun () -> Http_connection.end_connection conn verdict) with
       | Eio.Cancel.Cancelled _ as exn -> raise exn
       | exn ->
         Diag.warn "http_client" "post_sync_once cleanup failed: %s" (Printexc.to_string exn))
  in
  let release_connection reason = end_request_connection (Close reason) in
  (* An unclassified exception is still a transport failure, and this function
     returns a result. Re-raising it made the return type a half-truth: cohttp-eio
     signals a peer close with [failwith "connection closed by peer"]
     (cohttp-eio/client.ml:60), classify_network_exn rightly answers [None] for prose
     rather than inventing a network kind, and the exception then escaped every
     caller. Two suites caught it — exact-output single-surface's receipt phase
     matrix and one-dispatch framing's stale-cache case — through different call
     paths, which is the signal that the fix belongs at this single choke point
     rather than at each boundary.

     Reserved exceptions (cancellation) are re-raised first, unchanged. When the
     tracked connection saw the transport's end of file, the exception is that
     close, as on the stream path ({!eof_error}): a parked connection the peer
     had closed fails the way a fresh one does (RFC-0492 §3.3).
     [Unknown_provider_failure] states that the failure was not classified instead
     of guessing a kind; the message is diagnostics only, per the note on
     [provider_failure_to_string] telling consumers to branch on the kind and never
     parse the string. *)
  let http_error_of_exn exn =
    match Http_error.classify_network_exn exn with
    | Some error -> error
    | None ->
      end_request_connection (Close (Http_connection.failure_close_reason wire));
      Reserved_exn.reraise_if_reserved exn;
      if !transport_eof_seen
      then Http_connection.eof_error exn
      else
        Http_error.ProviderFailure
          { kind = Http_error.Unknown_provider_failure { reason = Some (Printexc.to_string exn) }
          ; message = "unclassified transport exception"
          }
  in
  let fail_exn exn = Error (http_error_of_exn exn) in
  let total_started_at =
    match body_deadline with
    | Unbounded -> None
    | Bounded (clock, _) -> Some (clock, Eio.Time.now clock)
  in
  let total_deadline_error timeout_s =
    Http_error.TimeoutError
      { message =
          Printf.sprintf
            "post_sync_once body_timeout_s total deadline exceeded after %.17g seconds"
            timeout_s
      ; phase = Http_error.Wall_clock
      }
  in
  let headers_deadline =
    match connect_deadline, body_deadline with
    | Unbounded, Unbounded -> None
    | Bounded (clock, timeout_s), Unbounded -> Some (clock, timeout_s, `Connect)
    | Unbounded, Bounded (clock, timeout_s) -> Some (clock, timeout_s, `Total)
    | Bounded (connect_clock, connect_timeout_s), Bounded (body_clock, body_timeout_s) ->
      if connect_timeout_s <= body_timeout_s
      then Some (connect_clock, connect_timeout_s, `Connect)
      else Some (body_clock, body_timeout_s, `Total)
  in
  let with_headers_deadline f =
    match headers_deadline with
    | None -> f ()
    | Some (clock, timeout_s, owner) ->
      (match Under_deadline.run clock timeout_s f with
       | Ok result -> result
       | Error `Timeout ->
         Error
           (match owner with
            | `Connect ->
              Http_error.TimeoutError
                { message =
                    Printf.sprintf
                      "post_sync_once connect_timeout_s exceeded after %.17g seconds"
                      timeout_s
                ; phase = Http_error.Http_operation
                }
            | `Total -> total_deadline_error timeout_s))
  in
  let post_result =
    try
      with_headers_deadline (fun () ->
        let* conn = Http_connection.open_connection cache ~sw ~net ~origin in
        connection := Some conn;
        let client = Http_connection.tracked_client ~wire (Http_connection.held_flow conn) in
        let* () = admit_post before_send in
        phase := Dispatch_started;
        Http_client_phase_observer.observe Http_client_phase_observer.Dispatch_started;
        Http_request_observer.dispatch_entered observation;
        let response, response_body =
          Cohttp_eio.Client.post
            ~sw
            client
            ~headers:header
            ~body:(Cohttp_eio.Body.of_string body)
            origin.Http_request_url.uri
        in
        let response_status =
          Cohttp.Response.status response |> Cohttp.Code.code_of_status
        in
        Http_request_observer.response_headers_received observation ~status:response_status;
        let response_header_evidence, retry_after_header =
          Cohttp.Response.headers response |> Http_response_headers.capture_response_header_evidence
        in
        phase := Response_received;
        status := Some response_status;
        Http_client_phase_observer.observe
          (Http_client_phase_observer.Response_received response_status);
        Ok
          ( response
          , response_body
          , response_status
          , response_header_evidence
          , retry_after_header ))
    with
    | Eio.Time.Timeout as exn ->
      release_connection Request_failed;
      raise exn
    | exn -> fail_exn exn
  in
  match post_result with
  | Error error ->
    end_request_connection (Close (Http_connection.failure_close_reason wire));
    fail error
  | Ok
      ( response
      , response_body
      , response_status
      , response_header_evidence
      , retry_after_header ) ->
    let body_outcome =
      try
        match body_deadline, total_started_at with
        | Unbounded, None ->
          (match read_response_body ~max_response_bytes ~response ~transport_eof_seen response_body with
           | Ok body -> `Body body
           | Error error -> `Failed error)
        | Bounded (clock, timeout_s), Some (_, started_at) ->
          let elapsed = Eio.Time.now clock -. started_at in
          let remaining = timeout_s -. elapsed in
          if remaining <= 0.0
          then `Deadline_passed timeout_s
          else (
            match
              Under_deadline.run clock remaining (fun () ->
                read_response_body ~max_response_bytes ~response ~transport_eof_seen response_body)
            with
            | Ok (Ok body) -> `Body body
            | Ok (Error error) -> `Failed error
            | Error `Timeout -> `Deadline_passed timeout_s)
        | Unbounded, Some _ | Bounded _, None ->
          invalid_arg "Http_client.post_sync_once: inconsistent total deadline state"
      with
      | Eio.Time.Timeout as exn ->
        release_connection Request_failed;
        raise exn
      | exn -> `Failed (http_error_of_exn exn)
    in
    let response_of body_receipt =
      let body = Http_error.refusal_body_text body_receipt in
      let resp_headers = Cohttp.Response.headers response in
      { response =
          { status = response_status
          ; body
          ; retry_after_header
          ; content_type = Http_response_headers.content_type_of_response_headers resp_headers
          ; rate_limit_headers = Http_response_headers.rate_limit_headers_of_response_headers resp_headers
          }
      ; body_receipt
      ; response_header_evidence
      }
    in
    (match body_outcome with
     | `Failed error ->
       release_connection Request_failed;
       fail error
     | `Deadline_passed timeout_s when is_success_status response_status ->
       (* The body is the answer; without it there is none. *)
       release_connection Request_failed;
       fail (total_deadline_error timeout_s)
     | `Deadline_passed _ ->
       (* A refusing status line is the provider's answer, and it is already
          in hand with its headers: a body that does not arrive in time does
          not turn the refusal into silence. The connection has unread
          bytes on it and is not parked. *)
       release_connection Body_not_drained;
       Ok (response_of Http_error.Not_received_in_window)
     | `Body response_body ->
       (* cohttp ends a body at the peer's close without an error, so the
          transport's end of file is read from the tracked connection. *)
       let body = if !transport_eof_seen then `Transport_ended else `Drained in
       end_request_connection
         (Reuse_verdict.decide ~request_headers:header ~response ~body);
       Ok (response_of (Http_error.Received response_body)))
;;

let dispatch_sync_request
      ?cache
      ?before_send
      ?clock
      ?connect_timeout_s
      ?body_timeout_s
      ?max_response_bytes
      ~net
      request
      ()
  =
  let before_dispatch error = Error (Before_dispatch_error error) in
  match resolve_max_response_bytes ~operation:"dispatch_sync_request" max_response_bytes with
  | Error error -> before_dispatch error
  | Ok max_response_bytes ->
    (match
       resolve_explicit_deadline
         ~operation:"post_sync_once"
         ~parameter:"connect_timeout_s"
         ~clock
         ~timeout_s:connect_timeout_s
     with
     | Error error -> before_dispatch error
     | Ok connect_deadline ->
       (match
          resolve_explicit_deadline
            ~operation:"post_sync_once"
            ~parameter:"body_timeout_s"
            ~clock
            ~timeout_s:body_timeout_s
        with
        | Error error -> before_dispatch error
        | Ok body_deadline ->
          post_sync_once_after_validation
            ?cache
            ?before_send
            ~connect_deadline
            ~body_deadline
            ~max_response_bytes
            ~net
            ~request
            ()))
;;

let post_sync_once_with_evidence
      ?cache
      ?clock
      ?connect_timeout_s
      ?body_timeout_s
      ~net
      ~url
      ~headers
      ~body
      ()
  =
  match prepare_sync_request ~url ~headers ~body with
  | Error error -> Error (Before_dispatch_error error)
  | Ok request ->
    dispatch_sync_request
      ?cache
      ?clock
      ?connect_timeout_s
      ?body_timeout_s
      ~net
      request
      ()
;;

let post_sync_once
      ?cache
      ?clock
      ?connect_timeout_s
      ?body_timeout_s
      ~net
      ~url
      ~headers
      ~body
      ()
  =
  match
    post_sync_once_with_evidence
      ?cache
      ?clock
      ?connect_timeout_s
      ?body_timeout_s
      ~net
      ~url
      ~headers
      ~body
      ()
  with
  | Ok receipt -> Ok receipt.response
  | Error error -> Error error
;;


(* Which budget bounds the phase before the response headers, so the
   timeout it raises is reported as the budget that was spent. *)
type pre_header_budget =
  | Connect_budget
  | First_event_budget

(* The phase before the response headers -- the connection (TCP, TLS), the
   request and the wait for the status line -- runs under the narrower of
   the connect budget and the first-event budget. The first-event budget is
   the operator's word on how long a provider may stay silent before its
   first token, and silence before the headers is that silence: what this
   phase spends of it is handed to the reader, which arms the rest, so the
   budget is one window from the request to the first token. A server that
   accepts the request and never answers never reaches the reader. Two
   steps the window cannot end: [getaddrinfo] runs in a systhread with no
   cancellation, so a closed window is observed once the lookup returns,
   and the resolver's own timeout is the bound until then; and an https
   connection loads the system trust store ([Api_common.tls_client_config])
   synchronously on this domain, so no timer runs until it is back. The
   load is cached once it succeeds; a load that fails is made again,
   synchronously, by every https connection until one succeeds. On a
   connection that loads the store the two steps are one stretch, the
   load and then the lookup with no suspension between them, so the
   window is observed after their sum, not after the longer. *)
let pre_header_deadline
      ~(connect : 'clock explicit_deadline)
      ~(first_event : 'clock explicit_deadline)
  : 'clock explicit_deadline * pre_header_budget
  =
  match connect, first_event with
  | Unbounded, Unbounded -> Unbounded, Connect_budget
  | (Bounded _ as connect), Unbounded -> connect, Connect_budget
  | Unbounded, (Bounded _ as first_event) -> first_event, First_event_budget
  | Bounded (clock, connect_s), Bounded (_, first_event_s) ->
    if connect_s <= first_event_s
    then Bounded (clock, connect_s), Connect_budget
    else Bounded (clock, first_event_s), First_event_budget
;;

let%test "pre-header phase: a first-event budget stands in for an undeclared connect budget" =
  match pre_header_deadline ~connect:Unbounded ~first_event:(Bounded ((), 600.0)) with
  | Bounded ((), 600.0), First_event_budget -> true
  | (Unbounded | Bounded (_, _)), (Connect_budget | First_event_budget) -> false
;;

let%test "pre-header phase: the narrower declared budget names itself" =
  match
    ( pre_header_deadline ~connect:(Bounded ((), 30.0)) ~first_event:(Bounded ((), 600.0))
    , pre_header_deadline ~connect:(Bounded ((), 900.0)) ~first_event:(Bounded ((), 600.0)) )
  with
  | (Bounded ((), 30.0), Connect_budget), (Bounded ((), 600.0), First_event_budget) -> true
  | ( ((Unbounded | Bounded (_, _)), (Connect_budget | First_event_budget))
    , ((Unbounded | Bounded (_, _)), (Connect_budget | First_event_budget)) ) -> false
;;

let%test "pre-header phase: nothing declared stays unbounded" =
  match pre_header_deadline ~connect:Unbounded ~first_event:Unbounded with
  | Unbounded, Connect_budget -> true
  | (Unbounded, First_event_budget) | (Bounded (_, _), _) -> false
;;

exception Stream_observer_failed of exn * Printexc.raw_backtrace

let run_stream_observer observe =
  match observe () with
  | () -> ()
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    Reserved_exn.reraise_if_reserved exn;
    raise (Stream_observer_failed (exn, backtrace))
;;

let with_post_stream
      ?cache
      ?before_send
      ?clock
      ?connect_timeout_s
      ?first_event_timeout_s
      ?on_response_status
      ?on_rate_limit_headers
      ~net
      ~url
      ~headers
      ~body
      ~f
      ()
  =
  Http_request_observer.with_call ~mode:Streaming ~body @@ fun observation ->
  let* connect_deadline =
    resolve_explicit_deadline
      ~operation:"with_post_stream"
      ~parameter:"connect_timeout_s"
      ~clock
      ~timeout_s:connect_timeout_s
  in
  let* first_event_deadline =
    resolve_explicit_deadline
      ~operation:"with_post_stream"
      ~parameter:"first_event_timeout_s"
      ~clock
      ~timeout_s:first_event_timeout_s
  in
  let deadline, pre_header_budget =
    pre_header_deadline ~connect:connect_deadline ~first_event:first_event_deadline
  in
  (* When the request's window opens, on the clock the budgets are counted
     on. What the pre-header phase spends of the first-event budget is
     handed to [f], so the reader arms the rest of that budget and not a
     second full one: the budget is one window from here to the first
     token. Without a clock no budget is armed anywhere and the elapsed time
     is not read. *)
  let window_opened = Option.map (fun clock -> clock, Eio.Time.now clock) clock in
  Eio.Switch.run
  @@ fun sw ->
  (* Phase 1a: the connection, the request and the response headers, one
     window under [deadline] (see [pre_header_deadline]); a refusal's body
     is then read under what that window has left, and a body that does not
     arrive in time still yields the refusal, with the status and headers
     received and no body. The connection is made inside the window:
     the TCP connect and the TLS handshake are the first things a dead or
     blackholed endpoint stalls on. Cohttp_eio.Client.post returns once
     headers are parsed (body is a lazy flow), so a 200's body is left to
     [f]: wrapping only this stage in [catch_network] keeps a pre-header
     stall as a [TimeoutError] named for its budget without absorbing
     body-phase timeouts (first-token / prefill wait, inter-chunk idle).

     Streaming is handled manually rather than through [with_client] so the
     connection is NOT parked until [f] has fully consumed the reader. *)
  let post_result =
    Http_error.catch_network (fun () ->
      let* origin = Http_request_url.parse_uri url in
      let headers_with_length =
        ("content-length", string_of_int (String.length body))
        :: maybe_add_connection_close ?cache headers
      in
      let hdr = Http.Header.of_list headers_with_length in
      (* The window as an instant, so the refusal body below can run under
         what the headers left of it. *)
      let closes_at =
        match deadline with
        | Unbounded -> None
        | Bounded (clock, timeout_s) -> Some (clock, Eio.Time.now clock +. timeout_s)
      in
      (* A connection handed back as the window closes is the connection:
         the window's verdict stands only when nothing had returned. The
         timeout is raised as [Eio.Time.Timeout] so [catch_network] names it
         as it names any window's. *)
      let under_the_window f =
        match closes_at with
        | None -> f ()
        | Some (clock, closes_at) ->
          (match Under_deadline.run clock (closes_at -. Eio.Time.now clock) f with
           | Ok answer -> answer
           | Error `Timeout -> raise Eio.Time.Timeout)
      in
      (* Held outside the window for the cancellation that comes from
         outside it, at the handoff. *)
      let connection = ref None in
      let wire = Request_wire.create () in
      let close_connection () =
        match !connection with
        | None -> ()
        | Some conn ->
          connection := None;
          Http_connection.end_connection conn (Close (Http_connection.failure_close_reason wire))
      in
      let* answer =
        match
          under_the_window (fun () ->
            let* conn = Http_connection.open_connection cache ~sw ~net ~origin in
            connection := Some conn;
            let transport_eof_seen = Request_wire.eof_seen wire in
            let client = Http_connection.tracked_client ~wire (Http_connection.held_flow conn) in
            let* () = match admit_post before_send with
              | Ok () -> Ok ()
              | Error _ as denied -> close_connection (); denied in
            Http_request_observer.dispatch_entered observation;
            match
              Cohttp_eio.Client.post
                ~sw
                client
                ~headers:hdr
                ~body:(Cohttp_eio.Body.of_string body)
                origin.Http_request_url.uri
            with
            | resp, resp_body ->
              let status = Cohttp.Response.status resp in
              Http_request_observer.response_headers_received observation
                ~status:(Cohttp.Code.code_of_status status);
              Option.iter
                (fun observe -> observe (Cohttp.Code.code_of_status status))
                on_response_status;
              (match on_rate_limit_headers with
               | None -> ()
               | Some observe ->
                 Option.iter
                   observe
                   (Http_response_headers.rate_limit_headers_of_response_headers (Cohttp.Response.headers resp)));
              (match status with
               | `OK -> Ok (`Stream_headers (conn, transport_eof_seen, resp, resp_body))
               | _ -> Ok (`Refusal_headers (conn, transport_eof_seen, resp, resp_body)))
            | exception (Eio.Cancel.Cancelled _ as exn) ->
              (* The window closing arrives here as cancellation, and so does
                 an outer cancel; either way the socket must not outlive the
                 request on the cache's switch, and the cancellation itself
                 is not something to classify. *)
              Eio.Cancel.protect close_connection;
              raise exn
            | exception exn ->
              (* A peer that closes during the request or the status line
                 reads as End_of_file through the tracked connection; an
                 exception the classifier does not know is that EOF when the
                 tracker saw one, and escapes otherwise. *)
              close_connection ();
              (match Http_error.classify_network_exn exn with
               | Some e -> Error e
               | None when !transport_eof_seen -> Error (Http_connection.eof_error exn)
               | None -> raise exn))
        with
        | answer -> answer
        | exception (Eio.Cancel.Cancelled _ as exn) ->
          Eio.Cancel.protect close_connection;
          raise exn
        | exception exn ->
          (* [Eio.Time.Timeout] from the window, or the status observer. *)
          close_connection ();
          raise exn
      in
      match answer with
      | `Refusal_headers (conn, transport_eof_seen, resp, resp_body) ->
        let code = Cohttp.Code.code_of_status (Cohttp.Response.status resp) in
        let resp_headers = Cohttp.Response.headers resp in
        let retry_after_header = Http_response_headers.retry_after_header_of_response_headers resp_headers in
        (* A refusal's body is the rest of the provider's answer, read under
           what the window has left. The status line and its headers are
           already the answer: a body that does not arrive in time does not
           turn a refusal into silence, so the refusal is returned with the
           status and headers received and its body [Not_received_in_window]
           -- which a consumer must not read as a body the provider left
           empty, the reason it carried being unread. A refusal's connection
           ends through the same verdict as an answer's (RFC-0492 §3.2): a
           refusal read to its end on a persistent connection is parked. *)
        let content_type = Http_response_headers.content_type_of_response_headers resp_headers in
        let refusal body =
          Error
            (Http_error.HttpError
               { code
               ; body = Http_error.refusal_body_of_response ~content_type body
               ; retry_after_header
               })
        in
        let body_state = ref `Failed in
        Fun.protect
          ~finally:(fun () ->
            let body =
              match !body_state with
              | `Drained when !transport_eof_seen -> `Transport_ended
              | (`Drained | `Not_drained | `Failed) as state -> state
            in
            Http_connection.end_connection conn
              (Reuse_verdict.decide ~request_headers:hdr ~response:resp ~body))
          (fun () ->
             let read_body () =
               match
                 read_response_body ~response:resp ~transport_eof_seen resp_body
               with
               | Ok refusal_body -> Ok refusal_body
               | Error err -> Error err
               | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
               | exception exn ->
                 (match Http_error.classify_network_exn exn with
                  | Some e -> Error e
                  | None when !transport_eof_seen -> Error (Http_connection.eof_error exn)
                  | None -> raise exn)
             in
             (* No guard on a window already spent: [Under_deadline.run]
                keeps the read's outcome whenever the read finished, and a
                body cohttp already buffered with the headers finishes
                without suspending. A read that does suspend ends at the
                window as it did. *)
             let body_result =
               match closes_at with
               | None -> Ok (read_body ())
               | Some (clock, closes_at) ->
                 Under_deadline.run clock (closes_at -. Eio.Time.now clock) read_body
             in
             match body_result with
             | Ok (Ok refusal_body) ->
               body_state := `Drained;
               Http_client_diagnostics.profile_opaque_client_error
                 ~url
                 ~code
                 ~resp_headers
                 ~request_headers:headers_with_length
                 ~request_body:body
                 ~response_body:refusal_body;
               refusal (Http_error.Received refusal_body)
             | Ok (Error err) -> Error err
             | Error `Timeout ->
               body_state := `Not_drained;
               refusal Http_error.Not_received_in_window)
      | `Stream_headers (conn, transport_eof_seen, resp, resp_body) ->
        (try
           (* EOF proves the body was drained; it does not prove the connection
              may be reused. A response with neither content-length nor chunked
              framing is delimited BY the close, so its EOF arrives precisely
              because the peer went away. The same predicate the synchronous
              path uses answers the second question. *)
           let reuse = Reuse_verdict.decide ~request_headers:hdr ~response:resp in
           let safe_body = safe_cohttp_response_flow resp_body in
           let reader =
             Eio.Buf_read.of_flow ~max_size:Api_common.max_response_body safe_body
           in
           Ok (conn, reuse, transport_eof_seen, reader)
         with
         | exn ->
           Http_connection.end_connection conn (Close Request_failed);
           (match Http_error.classify_network_exn exn with
            | Some e -> Error e
            | None when !transport_eof_seen -> Error (Http_connection.eof_error exn)
            | None -> raise exn)))
  in
  (* [catch_network] names every [Eio.Time.Timeout] [Http_operation]. When
     the window that closed was the first-event budget, the provider was
     silent for the whole time the operator allowed before a first token,
     and the phase says so: the consumers that rotate on a silent prefill
     read [First_token], and a connect budget that was never declared is
     not what ran out. *)
  let post_result =
    match post_result, pre_header_budget with
    | Error (Http_error.TimeoutError { phase = Http_error.Http_operation; _ }), First_event_budget ->
      Error
        (Http_error.TimeoutError
           { message = "no response headers before the first-event budget ran out"
           ; phase = Http_error.First_token
           })
    | ((Ok _ | Error (Http_error.HttpError _)), (Connect_budget | First_event_budget))
    | (Error (Http_error.NetworkError _ | Http_error.Connect_failed _), (Connect_budget | First_event_budget))
    | ( Error
          (Http_error.TimeoutError
             { message = _
             ; phase =
                 ( Http_error.Queue
                 | Http_error.First_token
                 | Http_error.Wall_clock
                 | Http_error.Capacity_backpressure
                 | Http_error.Http_operation
                 | Http_error.Non_streaming_body
                 | Http_error.Stream_body
                 | Http_error.Stream_idle _
                 | Http_error.Provider_step
                 | Http_error.Unknown_timeout )
             })
      , (Connect_budget | First_event_budget) )
    | (Error (Http_error.AcceptRejected _), (Connect_budget | First_event_budget))
    | (Error (Http_error.ProviderTerminal _), (Connect_budget | First_event_budget))
    | (Error (Http_error.ProviderFailure _), (Connect_budget | First_event_budget)) -> post_result
  in
  (* Phase 1b: body consumption. Deliberately OUTSIDE [catch_network]: a
     body-phase [Eio.Time.Timeout] is phase-distinct from the connect /
     headers phase and must not be mislabelled [Http_operation]. [f] owns
     phase-aware timeout handling and must convert [Eio.Time.Timeout] into a
     typed [Error] (see [Complete_stream.body_logic] and the Streaming
     callers). A body-phase timeout that [f] lets propagate escapes this
     function as the raw exception.

     The connection is parked back into the cache only after [f] returns
     successfully, ensuring the reader is no longer using the flow. *)
  let* conn, reuse, transport_eof_seen, reader = post_result in
  let pre_header_elapsed_s =
    match window_opened with
    | Some (clock, opened_at) -> Eio.Time.now clock -. opened_at
    | None -> 0.0
  in
  let body_result =
    try Ok (f ~pre_header_elapsed_s reader) with
    | Stream_observer_failed (exn, backtrace) ->
      Eio.Cancel.protect (fun () -> Http_connection.end_connection conn (Close Request_failed));
      Printexc.raise_with_backtrace exn backtrace
    | Eio.Time.Timeout ->
      (* Body-phase timeout. Stream-state-aware callers ([Complete_stream])
           catch this inside [f] and emit the precise [First_token] /
           [Stream_idle] phase. Callers that let it propagate (e.g.
           [Streaming]) get [Unknown_timeout] as a safe default rather
           than it being mislabelled [Http_operation] (the connect /
           headers phase, which a body-phase timeout is not). *)
      Error
        (Http_error.TimeoutError
           { message = "stream body timed out (awaiting first token / inter-chunk idle)"
           ; phase = Http_error.Unknown_timeout
           })
    | Eio.Cancel.Cancelled _ as exn ->
      (* Checked before the end-of-file branch below: a cancellation after the
         transport reported end of file is still a cancellation. The
         connection is closed first, so a cached socket does not stay open
         on the cache's switch. *)
      Eio.Cancel.protect (fun () -> Http_connection.end_connection conn (Close Request_failed));
      raise exn
    | exn ->
      (match Http_error.classify_network_exn exn with
       | Some e -> Error e
       | None when !transport_eof_seen -> Error (Http_connection.eof_error exn)
       | None ->
         (* Other unclassified exceptions escape, so close the connection
            before re-raising to avoid leaking a cached socket bound to the
            long-lived cache switch. *)
         Eio.Cancel.protect (fun () ->
           Http_connection.end_connection conn (Close Request_failed));
         raise exn)
  in
  let body =
    match body_result with
    | Error _ -> `Failed
    | Ok _ when !transport_eof_seen -> `Transport_ended
    | Ok _ when not (Eio.Buf_read.eof_seen reader) -> `Not_drained
    | Ok _ -> `Drained
  in
  Http_connection.end_connection conn (reuse ~body);
  body_result
;;

[@@@coverage off]

let%test "oversized response is typed without draining" =
  let source =
    Eio.Flow.string_source (String.make (Api_common.max_response_body + 1) 'x')
  in
  match
    read_response_body
      ~response:(Cohttp.Response.make ())
      ~transport_eof_seen:(ref false)
      source
  with
  | Error (Http_error.ProviderFailure { kind = Http_error.Response_body_too_large { limit_bytes }; _ }) ->
    limit_bytes = Api_common.max_response_body
  | Ok _
  | Error
      ( Http_error.HttpError _
      | Http_error.NetworkError _
      | Http_error.Connect_failed _
      | Http_error.TimeoutError _
      | Http_error.AcceptRejected _
      | Http_error.ProviderTerminal _
      | Http_error.ProviderFailure
          { kind =
              ( Http_error.Capacity_exhausted _
              | Http_error.Hard_quota _
              | Http_error.Capability_mismatch _
              | Http_error.Cli_policy_invalid _
              | Http_error.Cli_startup_failed _
              | Http_error.Provider_parse_error _
              | Http_error.Provider_wire_error _
              | Http_error.Provider_reported_error _
              | Http_error.Provider_interrupted
              | Http_error.Empty_completion _
              | Http_error.Context_overflow _
              | Http_error.Unknown_provider_failure _ )
          ; message = _
          } ) -> false
;;

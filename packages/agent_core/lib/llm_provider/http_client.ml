(** HTTP client for LLM provider endpoints.

    Wraps Eio + cohttp-eio with TLS. All network and HTTP-level errors
    are captured as {!http_error} so callers do not need [try/with].

    Each synchronous request without a [connection_cache] creates a one-shot
    client and explicitly closes the underlying TCP connection as soon as the
    response body is fully consumed. With a cache, connections are bound to
    the cache's switch and reused until eviction or switch release.

    @since 0.45.0 *)

open Result.Syntax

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

(* A POST names its Content-Length, so it is not sent with chunked transfer
   encoding: Ollama's yyjson parser rejects chunked bodies with "Value looks
   like object, but can't find closing '}' symbol". *)
let post_headers ?cache ~body headers =
  ("content-length", string_of_int (String.length body))
  :: maybe_add_connection_close ?cache headers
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
        let headers = post_headers ?cache ~body headers in
        let hdr = Http.Header.of_list headers in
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
          ~request_headers:headers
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

let dispatch_failure ~phase ~status error =
  match phase, status with
  | Before_dispatch, None -> Before_dispatch_error error
  | (Dispatch_started, None | Response_received, Some _)
    when Http_error.is_connect_failed error ->
    invalid_arg "Http_client.dispatch_failure: a connect failure after dispatch started"
  | Dispatch_started, None -> Dispatch_started_error error
  | Response_received, Some status -> Response_received_error { status; error }
  | Before_dispatch, Some _ | Dispatch_started, Some _ | Response_received, None ->
    invalid_arg "Http_client.dispatch_failure: inconsistent phase and status"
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
  let fail error = Error (dispatch_failure ~phase:!phase ~status:!status error) in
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
      ?before_send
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
      ?before_send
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

(* ── Streaming request ─────────────────────────────────── *)

(* Which budget bounds the phase before the response headers, so the
   timeout is reported as the budget that was spent. *)
type pre_header_budget =
  | Connect_budget
  | First_event_budget

type 'clock pre_header_window =
  | Open_ended
  | Closes_at of
      { clock : 'clock
      ; instant : float
      ; budget : pre_header_budget
      }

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
let open_pre_header_window ~connect ~first_event =
  let closes clock timeout_s budget =
    Closes_at { clock; instant = Eio.Time.now clock +. timeout_s; budget }
  in
  match connect, first_event with
  | Unbounded, Unbounded -> Open_ended
  | Bounded (clock, connect_s), Unbounded -> closes clock connect_s Connect_budget
  | Unbounded, Bounded (clock, first_event_s) ->
    closes clock first_event_s First_event_budget
  | Bounded (clock, connect_s), Bounded (_, first_event_s) ->
    if connect_s <= first_event_s
    then closes clock connect_s Connect_budget
    else closes clock first_event_s First_event_budget
;;

(* [f]'s answer, or the budget that ran out before it finished. A window that
   is already spent still runs [f]: {!Under_deadline.run} keeps an answer
   found without suspending. *)
let within window f =
  match window with
  | Open_ended -> Ok (f ())
  | Closes_at { clock; instant; budget } ->
    Under_deadline.run clock (instant -. Eio.Time.now clock) f
    |> Result.map_error (fun `Timeout -> budget)
;;

(* A spent first-event budget means that the provider was silent for the whole
   time the operator allowed before a first token. The phase says so, because
   the consumers that rotate on a silent prefill read [First_token]. *)
let no_headers_in_time = function
  | Connect_budget ->
    Http_error.TimeoutError
      { message = "no response headers before the connect budget ran out"
      ; phase = Http_error.Http_operation
      }
  | First_event_budget ->
    Http_error.TimeoutError
      { message = "no response headers before the first-event budget ran out"
      ; phase = Http_error.First_token
      }
;;

(* A response whose headers have arrived and whose body is unread. *)
type response_head =
  { connection : Http_connection.held_connection
  ; transport_eof_seen : bool ref
  ; request_headers : Http.Header.t
  ; response : Http.Response.t
  ; body : Cohttp_eio.Body.t
  }

let end_response head body =
  Http_connection.end_connection
    head.connection
    (Reuse_verdict.decide
       ~request_headers:head.request_headers
       ~response:head.response
       ~body)
;;

(* The connection, the request and the response headers. The connection is
   made inside the window: the TCP connect and the TLS handshake are the first
   things a dead or blackholed endpoint stalls on.

   Whatever ends the request before its headers closes the connection here,
   because a leased one is on the cache's switch and would stay open. That
   includes a cancellation that arrives from outside the window just as the
   connection is handed back. *)
let request_head
      ?cache
      ?before_send
      ~window
      ~sw
      ~net
      ~origin
      ~request_headers
      ~body
      ~on_headers
      observation
  =
  let wire = Request_wire.create () in
  let transport_eof_seen = Request_wire.eof_seen wire in
  let opened = ref None in
  let close () =
    Option.iter
      (fun connection ->
         Http_connection.end_connection
           connection
           (Close (Http_connection.failure_close_reason wire)))
      !opened
  in
  let request () =
    let* connection = Http_connection.open_connection cache ~sw ~net ~origin in
    opened := Some connection;
    let client =
      Http_connection.tracked_client ~wire (Http_connection.held_flow connection)
    in
    let* () = admit_post before_send in
    Http_request_observer.dispatch_entered observation;
    let* response, body =
      match
        Cohttp_eio.Client.post
          ~sw
          client
          ~headers:request_headers
          ~body:(Cohttp_eio.Body.of_string body)
          origin.Http_request_url.uri
      with
      | answer -> Ok answer
      | exception exn ->
        let backtrace = Printexc.get_raw_backtrace () in
        Http_connection.request_failure ~transport_eof_seen exn backtrace
    in
    on_headers response;
    Ok { connection; transport_eof_seen; request_headers; response; body }
  in
  match within window request with
  | Ok (Ok _ as head) -> head
  | Ok (Error _ as failed) ->
    close ();
    failed
  | Error budget ->
    Eio.Cancel.protect close;
    Error (no_headers_in_time budget)
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    Eio.Cancel.protect close;
    Printexc.raise_with_backtrace exn backtrace
;;

(* A refusal's body is the rest of the provider's answer, read under what the
   window has left. The status line and its headers are already the answer: a
   body that does not arrive in time does not turn a refusal into silence, so
   it is returned with the status and headers received and its body
   [Not_received_in_window] -- which a consumer must not read as a body the
   provider left empty, the reason it carried being unread. A refusal's
   connection ends through the same verdict as an answer's (RFC-0492 §3.2): a
   refusal read to its end on a persistent connection is parked. *)
let read_refusal ~window ~profile head =
  let headers = Cohttp.Response.headers head.response in
  let refusal body =
    Http_error.HttpError
      { code = Cohttp.Code.code_of_status (Cohttp.Response.status head.response)
      ; body =
          Http_error.refusal_body_of_response
            ~content_type:(Http_response_headers.content_type_of_response_headers headers)
            body
      ; retry_after_header =
          Http_response_headers.retry_after_header_of_response_headers headers
      }
  in
  let read () =
    let { transport_eof_seen; response; body; _ } = head in
    match read_response_body ~response ~transport_eof_seen body with
    | result -> result
    | exception exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      Http_connection.request_failure ~transport_eof_seen exn backtrace
  in
  match within window read with
  | Ok (Ok body) ->
    end_response head (if !(head.transport_eof_seen) then `Transport_ended else `Drained);
    profile ~response:head.response ~response_body:body;
    refusal (Http_error.Received body)
  | Ok (Error error) ->
    end_response head `Failed;
    error
  | Error (Connect_budget | First_event_budget) ->
    end_response head `Not_drained;
    refusal Http_error.Not_received_in_window
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    Eio.Cancel.protect (fun () -> end_response head `Failed);
    Printexc.raise_with_backtrace exn backtrace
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

(* Hand the answer's body to [f], and park the connection only after [f] has
   returned and so no longer uses the flow. End of file on the reader proves
   the body was read; whether the connection may be used again is
   {!Reuse_verdict.decide}'s question, because a body that only the close
   delimits ends precisely when the peer goes away.

   Deliberately outside [catch_network]: a timeout here is not the headers'
   and must not be named [Http_operation]. [f] owns the phase-aware handling
   and turns [Eio.Time.Timeout] into a typed [Error] (see
   [Complete_stream.read_body] and the Streaming callers). *)
let read_answer ~f ~pre_header_elapsed_s head =
  let fail () = Eio.Cancel.protect (fun () -> end_response head `Failed) in
  match
    let reader =
      Eio.Buf_read.of_flow
        ~max_size:Api_common.max_response_body
        (safe_cohttp_response_flow head.body)
    in
    let answer = f ~pre_header_elapsed_s reader in
    answer, Eio.Buf_read.eof_seen reader
  with
  | answer, read_to_its_end ->
    end_response
      head
      (if !(head.transport_eof_seen)
       then `Transport_ended
       else if read_to_its_end
       then `Drained
       else `Not_drained);
    Ok answer
  | exception Stream_observer_failed (exn, backtrace) ->
    fail ();
    Printexc.raise_with_backtrace exn backtrace
  | exception Eio.Time.Timeout ->
    (* [Complete_stream] catches this inside [f] and names the phase. A caller
       that lets it out gets the phase as unknown, not the headers' phase. *)
    fail ();
    Error
      (Http_error.TimeoutError
         { message = "stream body timed out (awaiting first token / inter-chunk idle)"
         ; phase = Http_error.Unknown_timeout
         })
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    fail ();
    Http_connection.request_failure
      ~transport_eof_seen:head.transport_eof_seen
      exn
      backtrace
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
  let budget parameter timeout_s =
    resolve_explicit_deadline ~operation:"with_post_stream" ~parameter ~clock ~timeout_s
  in
  let* connect = budget "connect_timeout_s" connect_timeout_s in
  let* first_event = budget "first_event_timeout_s" first_event_timeout_s in
  let window = open_pre_header_window ~connect ~first_event in
  (* Without a clock no budget is armed anywhere, so the time spent is not
     read. *)
  let elapsed_s =
    match clock with
    | None -> Fun.const 0.0
    | Some clock ->
      let opened_at = Eio.Time.now clock in
      fun () -> Eio.Time.now clock -. opened_at
  in
  let on_headers response =
    let status = Cohttp.Code.code_of_status (Cohttp.Response.status response) in
    Http_request_observer.response_headers_received observation ~status;
    Option.iter (fun observe -> observe status) on_response_status;
    Option.iter
      (fun observe ->
         Cohttp.Response.headers response
         |> Http_response_headers.rate_limit_headers_of_response_headers
         |> Option.iter observe)
      on_rate_limit_headers
  in
  Eio.Switch.run
  @@ fun sw ->
  let* head =
    Http_error.catch_network (fun () ->
      let* origin = Http_request_url.parse_uri url in
      let headers = post_headers ?cache ~body headers in
      let* head =
        request_head
          ?cache
          ?before_send
          ~window
          ~sw
          ~net
          ~origin
          ~request_headers:(Http.Header.of_list headers)
          ~body
          ~on_headers
          observation
      in
      match Cohttp.Response.status head.response with
      | `OK -> Ok head
      | _ ->
        let profile ~response ~response_body =
          Http_client_diagnostics.profile_opaque_client_error
            ~url
            ~code:(Cohttp.Code.code_of_status (Cohttp.Response.status response))
            ~resp_headers:(Cohttp.Response.headers response)
            ~request_headers:headers
            ~request_body:body
            ~response_body
        in
        Error (read_refusal ~window ~profile head))
  in
  read_answer ~f ~pre_header_elapsed_s:(elapsed_s ()) head
;;

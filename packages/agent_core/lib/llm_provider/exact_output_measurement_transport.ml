open Http_error
open Http_client

let ( let* ) = Result.bind

type 'callback_error dispatch_intent =
  { committed : bool Atomic.t
  ; dispatch_started : bool Atomic.t
  ; commit_fence : unit -> (unit, 'callback_error) result
  ; mark_dispatch_started : unit -> unit
  }

type 'callback_error error =
  | Commit_failed of 'callback_error
  | Transport_failed of Http_client.post_sync_once_error

type connection = [ `Close | `Flow | `R | `Shutdown | `W ] Eio.Resource.t

type origin_scheme =
  | Origin_http
  | Origin_https

type validated_origin =
  { uri : Uri.t
  ; scheme : origin_scheme
  ; host : string
  ; port : int
  }

let create_dispatch_intent ~commit_fence ~mark_dispatch_started =
  { committed = Atomic.make false
  ; dispatch_started = Atomic.make false
  ; commit_fence
  ; mark_dispatch_started
  }
;;

let classify_network_exn = Http_error.classify_network_exn

type transport_exception_disposition =
  | Reserved_transport_exception
  | Typed_transport_error of Http_error.http_error

let transport_exception_disposition exn =
  match classify_network_exn exn with
  | Some error -> Typed_transport_error error
  | None ->
    (match exn with
     | Out_of_memory | Stack_overflow | Sys.Break | Eio.Cancel.Cancelled _ ->
       Reserved_transport_exception
     | _ ->
       Typed_transport_error
         (ProviderFailure
            { kind = Unknown_provider_failure { reason = Some (Printexc.to_string exn) }
            ; message = "unclassified transport exception"
            }))
;;

let%test "ordinary unclassified transport exceptions remain typed" =
  let is_unknown exn =
    match transport_exception_disposition exn with
    | Typed_transport_error (ProviderFailure { kind = Unknown_provider_failure _; _ }) ->
      true
    | Reserved_transport_exception | Typed_transport_error (HttpError _)
    | Typed_transport_error (NetworkError _) | Typed_transport_error (Connect_failed _)
    | Typed_transport_error (TimeoutError _)
    | Typed_transport_error (AcceptRejected _) | Typed_transport_error (ProviderTerminal _)
    | Typed_transport_error
        (ProviderFailure
           { kind =
               ( Capacity_exhausted _
               | Hard_quota _
               | Capability_mismatch _
               | Cli_policy_invalid _
               | Cli_startup_failed _
               | Provider_parse_error _
               | Provider_wire_error _
               | Provider_reported_error _
               | Provider_interrupted
               | Response_body_too_large _
               | Empty_completion _
               | Context_overflow _
                )
           ; _
           }) -> false
  in
  is_unknown (Failure "opaque failure") && is_unknown (Sys_error "opaque sys error")
;;

let invalid_url url detail =
  Error
    (NetworkError
       { message = Printf.sprintf "invalid URL %S: %s" url detail; kind = Unknown })
;;

let validate_uri url =
  if String.exists (fun c -> c = '\n' || c = '\r') url
  then invalid_url url "contains line break"
  else
    match Uri.of_string url with
    | exception Invalid_argument detail -> invalid_url url detail
    | uri ->
      let* scheme =
        match Option.map String.lowercase_ascii (Uri.scheme uri) with
        | Some "http" -> Ok Origin_http
        | Some "https" -> Ok Origin_https
        | Some unsupported ->
          invalid_url url (Printf.sprintf "unsupported scheme %S" unsupported)
        | None -> invalid_url url "missing HTTP scheme"
      in
      let* host =
        match Uri.host uri with
        | Some host when String.trim host <> "" -> Ok host
        | Some _ | None -> invalid_url url "missing host"
      in
      let* port =
        match Uri.port uri with
        | Some port when port > 0 && port <= 65535 -> Ok port
        | Some port -> invalid_url url (Printf.sprintf "invalid port %d" port)
        | None ->
          Ok
            (match scheme with
             | Origin_http -> 80
             | Origin_https -> 443)
      in
      Ok { uri; scheme; host; port }
;;

let validate_headers_and_body headers body =
  try
    let header = Http.Header.of_list headers in
    match Http.Header.get_multi header "content-length" with
    | [] -> Ok header
    | [ raw ] ->
      (match int_of_string_opt (String.trim raw) with
       | Some declared when declared = String.length body -> Ok header
       | Some declared ->
         Error
           (AcceptRejected
              { reason =
                  Printf.sprintf
                    "exact-output measurement Content-Length is %d but body is %d bytes"
                    declared
                    (String.length body)
              })
       | None ->
         Error
           (AcceptRejected
              { reason =
                  "exact-output measurement Content-Length is not a decimal integer"
              }))
    | _ ->
      Error
        (AcceptRejected
           { reason = "exact-output measurement has multiple Content-Length headers" })
  with
  | Invalid_argument reason -> Error (AcceptRejected { reason })
;;

let https_init_error_network_kind = function
  | Api_common.Ca_certs_unavailable _ | Api_common.Tls_config_unavailable _ -> Tls_error
;;

let resolve_origin net ({ uri; scheme; host; port } : validated_origin) =
  let net = (net :> [ `Generic ] Eio.Net.ty Eio.Resource.t) in
  let service = Int.to_string port in
  let* addresses =
    try
      match Eio.Net.getaddrinfo_stream ~service net host with
      | (_ :: _ as addresses) -> Ok addresses
      | [] ->
        Error
          (Connect_failed
             { message = Printf.sprintf "failed to resolve hostname: %s" host
             ; kind = Dns_failure
             })
    with
    | exn -> Http_error.connection_failure exn (Printexc.get_raw_backtrace ())
  in
  let* tls_wrap =
    match scheme with
    | Origin_https ->
      let wrap_error reason =
        Connect_failed
          { message =
              Printf.sprintf
                "HTTPS requested but TLS not available for %s: %s"
                (Uri.to_string uri)
                (Api_common.https_init_error_to_string reason)
          ; kind = https_init_error_network_kind reason
          }
      in
      let* wrap = Result.map_error wrap_error (Api_common.make_https_result ()) in
      Result.map (fun peer -> Some (wrap peer))
      @@ Result.map_error
           (fun reason ->
              Connect_failed
                { message =
                    Printf.sprintf
                      "https host %S of %s is neither an address nor a host name; the \
                       certificate cannot be checked against it: %s"
                      host
                      (Uri.to_string uri)
                      reason
                ; kind = Tls_error
                })
           (Api_common.tls_peer_of_host host)
    | Origin_http -> Ok None
  in
  Ok (net, addresses, tls_wrap)
;;

(* The TCP connect and the TLS handshake run before [phase := Dispatch_started],
   so every failure this function returns is [Connect_failed] (RFC #52028 §2.3).
   A deadline, a reserved exception and an unclassified exception are raised
   again, as before. *)
let make_connection ~sw ~net ~origin =
  let* net, addresses, tls_wrap = resolve_origin net origin in
  try
    let socket = Tcp_address_race.connect ~sw ~net addresses in
    let connection : connection =
      try
        match tls_wrap with
        | Some wrap -> (wrap socket :> connection)
        | None -> (socket :> connection)
      with exn ->
        let bt = Printexc.get_raw_backtrace () in
        Eio.Resource.close socket;
        Printexc.raise_with_backtrace exn bt
    in
    Ok connection
  with
  | exn -> Http_error.connection_failure exn (Printexc.get_raw_backtrace ())
;;

let read_response_body response_body =
  try
    Ok
      Eio.Buf_read.(
        of_flow ~max_size:Api_common.max_response_body response_body |> take_all)
  with
  | Eio.Buf_read.Buffer_limit_exceeded ->
    Error
      (ProviderFailure
         { kind = Response_body_too_large { limit_bytes = Api_common.max_response_body }
         ; message =
             Printf.sprintf
               "provider response exceeded %d bytes; connection closed without draining"
               Api_common.max_response_body
         })
;;

let retry_after_header response =
  match Http.Header.get_multi (Cohttp.Response.headers response) "retry-after" with
  | [ raw ] -> Http_retry_after.parse_seconds ~now:(Unix.gettimeofday ()) raw
  | [] | _ :: _ :: _ -> None
;;

let content_type_header response =
  match Http.Header.get (Cohttp.Response.headers response) "content-type" with
  | None -> None
  | Some raw ->
    (match String.trim raw with
     | "" -> None
     | trimmed -> Some trimmed)
;;

let close_connection connection =
  try Eio.Cancel.protect (fun () -> Eio.Resource.close connection) with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Diag.warn
      "exact_output_measurement_transport"
      "connection cleanup failed: %s"
      (Printexc.to_string exn)
;;

let post_sync_once_after_commit
      ~connect_deadline
      ~body_deadline
      ~net
      ~origin
      ~header
      ~body
      ~dispatch_intent
      ()
  =
  Eio.Switch.run
  @@ fun sw ->
  let phase = ref Before_dispatch in
  let status = ref None in
  let connection = ref None in
  let release_connection () =
    match !connection with
    | None -> ()
    | Some current ->
      connection := None;
      close_connection current
  in
  let staged_error error =
    match !phase, !status with
    | Before_dispatch, None -> Before_dispatch_error error
    (* Same rule as [Http_client.post_sync_once]: [Connect_failed] comes only
       from [make_connection], which ends before dispatch. *)
    | (Dispatch_started, None | Response_received, Some _)
      when Http_error.is_connect_failed error ->
      invalid_arg "exact-output measurement transport has a connect failure after dispatch"
    | Dispatch_started, None -> Dispatch_started_error error
    | Response_received, Some status -> Response_received_error { status; error }
    | Before_dispatch, Some _ | Dispatch_started, Some _ | Response_received, None ->
      invalid_arg "exact-output measurement transport has inconsistent receipt state"
  in
  let fail_exn exn =
    let backtrace = Printexc.get_raw_backtrace () in
    match transport_exception_disposition exn with
    | Typed_transport_error error -> Error error
    | Reserved_transport_exception ->
      release_connection ();
      Printexc.raise_with_backtrace exn backtrace
  in
  let total_started_at =
    match body_deadline with
    | Unbounded -> None
    | Bounded (deadline_clock, _) -> Some (deadline_clock, Eio.Time.now deadline_clock)
  in
  let total_deadline_error timeout_s =
    TimeoutError
      { message =
          Printf.sprintf
            "exact-output measurement body_timeout_s exceeded after %.17g seconds"
            timeout_s
      ; phase = Wall_clock
      }
  in
  let headers_deadline =
    match connect_deadline, body_deadline with
    | Unbounded, Unbounded -> None
    | Bounded (deadline_clock, timeout_s), Unbounded ->
      Some (deadline_clock, timeout_s, `Connect)
    | Unbounded, Bounded (deadline_clock, timeout_s) ->
      Some (deadline_clock, timeout_s, `Total)
    | Bounded (connect_clock, connect_timeout_s), Bounded (body_clock, body_timeout_s) ->
      if connect_timeout_s <= body_timeout_s
      then Some (connect_clock, connect_timeout_s, `Connect)
      else Some (body_clock, body_timeout_s, `Total)
  in
  let with_headers_deadline f =
    match headers_deadline with
    | None -> f ()
    | Some (deadline_clock, timeout_s, owner) ->
      (match Under_deadline.run deadline_clock timeout_s f with
       | Ok result -> result
       | Error `Timeout ->
         Error
           (match owner with
            | `Connect ->
              TimeoutError
                { message =
                    Printf.sprintf
                      "exact-output measurement connect_timeout_s exceeded after %.17g \
                       seconds"
                      timeout_s
                ; phase = Http_operation
                }
            | `Total -> total_deadline_error timeout_s))
  in
  let post_result =
    try
      with_headers_deadline (fun () ->
        let* current = make_connection ~sw ~net ~origin in
        connection := Some current;
        let client =
          Cohttp_eio.Client.make_generic (fun ~sw:_ _uri ->
            (current :> _ Eio.Flow.two_way))
        in
        let request_body = Cohttp_eio.Body.of_string body in
        phase := Dispatch_started;
        if not (Atomic.compare_and_set dispatch_intent.dispatch_started false true)
        then invalid_arg "exact-output measurement dispatch was already started";
        dispatch_intent.mark_dispatch_started ();
        let response, response_body =
          Cohttp_eio.Client.post
            ~sw
            client
            ~headers:header
            ~body:request_body
            origin.uri
        in
        let response_status =
          Cohttp.Response.status response |> Cohttp.Code.code_of_status
        in
        phase := Response_received;
        status := Some response_status;
        Ok (response, response_body, response_status))
    with
    | Eio.Time.Timeout as exn ->
      release_connection ();
      raise exn
    | exn -> fail_exn exn
  in
  match post_result with
  | Error error ->
    release_connection ();
    Error (staged_error error)
  | Ok (response, response_body, response_status) ->
    let body_result =
      try
        match body_deadline, total_started_at with
        | Unbounded, None -> read_response_body response_body
        | Bounded (deadline_clock, timeout_s), Some (_, started_at) ->
          let remaining = timeout_s -. (Eio.Time.now deadline_clock -. started_at) in
          if remaining <= 0.0
          then Error (total_deadline_error timeout_s)
          else (
            match
              Under_deadline.run deadline_clock remaining (fun () ->
                read_response_body response_body)
            with
            | Ok result -> result
            | Error `Timeout -> Error (total_deadline_error timeout_s))
        | Unbounded, Some _ | Bounded _, None ->
          invalid_arg "exact-output measurement transport has inconsistent deadline state"
      with
      | Eio.Time.Timeout as exn ->
        release_connection ();
        raise exn
      | exn -> fail_exn exn
    in
    (match body_result with
     | Error error ->
       release_connection ();
       Error (staged_error error)
     | Ok response_body ->
       let retry_after_header = retry_after_header response in
       let content_type = content_type_header response in
       let rate_limit_headers =
         Http_response_headers.rate_limit_headers_of_response_headers
           (Cohttp.Response.headers response)
       in
       release_connection ();
       Ok
         ({ status = response_status
          ; body = response_body
          ; retry_after_header
          ; content_type
          ; rate_limit_headers
          }
          : Http_client.raw_sync_response))
;;

let post_sync_once
      ?clock
      ?connect_timeout_s
      ?body_timeout_s
      ~net
      ~url
      ~headers
      ~body
      ~dispatch_intent
      ()
  =
  let before_dispatch error = Error (Transport_failed (Before_dispatch_error error)) in
  match
    Http_client.resolve_explicit_deadline
      ~operation:"exact_output_measurement"
      ~parameter:"connect_timeout_s"
      ~clock
      ~timeout_s:connect_timeout_s
  with
  | Error error -> before_dispatch error
  | Ok connect_deadline ->
    (match
       Http_client.resolve_explicit_deadline
         ~operation:"exact_output_measurement"
         ~parameter:"body_timeout_s"
         ~clock
         ~timeout_s:body_timeout_s
     with
     | Error error -> before_dispatch error
     | Ok body_deadline ->
       (match validate_uri url with
        | Error error -> before_dispatch error
        | Ok origin ->
          (match validate_headers_and_body headers body with
           | Error error -> before_dispatch error
           | Ok header ->
             if not (Atomic.compare_and_set dispatch_intent.committed false true)
             then
               invalid_arg "exact-output measurement dispatch intent was already consumed";
             (match dispatch_intent.commit_fence () with
              | Error cause -> Error (Commit_failed cause)
              | Ok () ->
                post_sync_once_after_commit
                  ~connect_deadline
                  ~body_deadline
                  ~net
                  ~origin
                  ~header
                  ~body
                  ~dispatch_intent
                  ()
                |> Result.map_error (fun error -> Transport_failed error)))))
;;

open Agent_core_test_deps
open Llm_provider
open Http_error

(* ── typed Eio classification tests ───────────────────── *)
let eio_exn err = Eio.Exn.create err

let multiple_io_exn errs =
  let combine acc err =
    let exn = eio_exn err in
    let bt = Printexc.get_callstack 0 in
    Eio.Exn.combine acc (exn, bt)
  in
  match errs with
  | [] -> eio_exn (Eio.Exn.Multiple_io [])
  | err :: errs ->
    fst (List.fold_left combine (eio_exn err, Printexc.get_callstack 0) errs)
;;

let rules =
  [ holds "network_error_kind: every kind reads back from its own spelling" (fun () ->
      (* A new kind stops the build at this exhaustive match. Add it to
         [every_kind] in the same edit, so the round trip covers it. *)
      let (_ : network_error_kind -> unit) = function
        | Connection_refused
        | Dns_failure
        | Unreachable
        | Tls_error
        | Timeout
        | Local_resource_exhaustion
        | Connection_reset
        | End_of_file
        | Unknown -> ()
      in
      let every_kind =
        [ Connection_refused
        ; Dns_failure
        ; Unreachable
        ; Tls_error
        ; Timeout
        ; Local_resource_exhaustion
        ; Connection_reset
        ; End_of_file
        ; Unknown
        ]
      in
      List.for_all
        (fun kind ->
           network_error_kind_of_string (network_error_kind_to_string kind) = Some kind)
        every_kind)
  ; holds "network_error_kind: a spelling no kind emits reads as None" (fun () ->
      network_error_kind_of_string "connection_refused_or_reset" = None)
  (* ── classify_network_exn / phase-mapping invariants ─────────── *)
  ; holds "classify_network_exn: Eio.Time.Timeout is Http_operation" (fun () ->
      (* A timeout classified HERE is a connect/headers-phase timeout
         ([catch_network] wraps only that phase in with_post_stream). Body-phase
         timeouts are intercepted before this point, so this stays accurate. *)
      match classify_network_exn Eio.Time.Timeout with
      | Some (TimeoutError { phase = Http_operation; _ }) -> true
      | Some (TimeoutError { phase = (Queue | (First_token | (Wall_clock | (Capacity_backpressure | (Non_streaming_body | (Stream_body | (Provider_step | (Unknown_timeout | Stream_idle _))))))));_})
      | Some (HttpError _ | (NetworkError _ | (Connect_failed _ | (AcceptRejected _ | (ProviderTerminal _ | ProviderFailure _)))))
      | None -> false)
  ; holds "classify_network_exn: non-network exn is None (propagates)" (fun () ->
      classify_network_exn Not_found = None)
  (* ── catch_network tests ─────────────────────────────── *)
  ; holds "catch_network maps End_of_file to NetworkError with kind" (fun () ->
      match catch_network (fun () -> raise End_of_file) with
      | Error (NetworkError { message; kind = End_of_file }) -> message = "End_of_file"
      | Ok _
      | Error
          ( HttpError _
          | NetworkError
              { message = _
              ; kind =
                  ( Connection_refused
                  | Dns_failure
                  | Unreachable
                  | Tls_error
                  | Timeout
                  | Local_resource_exhaustion
                  | Connection_reset
                  | Unknown )
              }
          | Connect_failed _
          | TimeoutError _
          | AcceptRejected _
          | ProviderTerminal _
          | ProviderFailure _ ) -> false)
  ; holds "catch_network re-raises text-only Sys_error" (fun () ->
      let expected = Sys_error "broken pipe" in
      try
        ignore (catch_network (fun () -> raise expected));
        false
      with
      | caught -> caught == expected)
  ; holds "catch_network re-raises text-only resource exhaustion" (fun () ->
      let expected = Sys_error "Too many open files" in
      try
        ignore (catch_network (fun () -> raise expected));
        false
      with
      | caught -> caught == expected)
  ; holds "catch_network re-raises text-only Failure resource exhaustion" (fun () ->
      let expected = Failure "EMFILE" in
      try
        ignore (catch_network (fun () -> raise expected));
        false
      with
      | caught -> caught == expected)
  ; holds "catch_network classifies Unix ECONNREFUSED" (fun () ->
      match
        catch_network (fun () -> raise (Unix.Unix_error (Unix.ECONNREFUSED, "connect", "")))
      with
      | Error (NetworkError { kind = Connection_refused; _ }) -> true
      | Ok _
      | Error
          ( HttpError _
          | NetworkError
              { message = _
              ; kind =
                  ( Dns_failure
                  | Unreachable
                  | Tls_error
                  | Timeout
                  | Local_resource_exhaustion
                  | Connection_reset
                  | End_of_file
                  | Unknown )
              }
          | Connect_failed _
          | TimeoutError _
          | AcceptRejected _
          | ProviderTerminal _
          | ProviderFailure _ ) -> false)
  ; holds "catch_network classifies Unix ETIMEDOUT" (fun () ->
      match
        catch_network (fun () -> raise (Unix.Unix_error (Unix.ETIMEDOUT, "connect", "")))
      with
      | Error (NetworkError { kind = Timeout; _ }) -> true
      | Ok _
      | Error
          ( HttpError _
          | NetworkError
              { message = _
              ; kind =
                  ( Connection_refused
                  | Dns_failure
                  | Unreachable
                  | Tls_error
                  | Local_resource_exhaustion
                  | Connection_reset
                  | End_of_file
                  | Unknown )
              }
          | Connect_failed _
          | TimeoutError _
          | AcceptRejected _
          | ProviderTerminal _
          | ProviderFailure _ ) -> false)
  (* ── classify_unix_error direct tests ──────────────── *)
  ; holds "classify_unix_error: EMFILE" (fun () ->
      classify_unix_error ~phase:Opening Unix.EMFILE = Local_resource_exhaustion)
  ; holds "classify_unix_error: ENFILE" (fun () ->
      classify_unix_error ~phase:Opening Unix.ENFILE = Local_resource_exhaustion)
  ; holds "classify_unix_error: ENOBUFS" (fun () ->
      classify_unix_error ~phase:Opened Unix.ENOBUFS = Local_resource_exhaustion)
  ; holds "classify_unix_error: EADDRNOTAVAIL is a shortage while opening, a lost path after" (fun () ->
      classify_unix_error ~phase:Opening Unix.EADDRNOTAVAIL = Local_resource_exhaustion
      && classify_unix_error ~phase:Opened Unix.EADDRNOTAVAIL = Unreachable)
  ; holds "classify_unix_error: EPIPE is End_of_file" (fun () ->
      classify_unix_error ~phase:Opened Unix.EPIPE = End_of_file)
  ; holds "classify_unix_error: ECONNRESET is Connection_reset" (fun () ->
      classify_unix_error ~phase:Opened Unix.ECONNRESET = Connection_reset)
  (* No route to the network or host is not a name-lookup failure: connect
     raises these after the name resolved (#52045). *)
  ; holds "classify_unix_error: every no-route errno is Unreachable" (fun () ->
      List.for_all
        (fun code -> classify_unix_error ~phase:Opening code = Unreachable)
        [ Unix.ENETUNREACH; Unix.EHOSTUNREACH; Unix.ENETDOWN; Unix.EHOSTDOWN ])
  ; holds "classify_network_exn: typed Eio refused" (fun () ->
      match
        classify_network_exn
          (eio_exn (Eio.Exn.X (Eio_unix.Unix_error (Unix.ECONNREFUSED, "connect", ""))))
      with
      | Some (NetworkError { kind = Connection_refused; _ }) -> true
      | Some (HttpError _ | NetworkError
              { message = _
              ; kind =
                  ( Dns_failure
                  | Unreachable
                  | Tls_error
                  | Timeout
                  | Local_resource_exhaustion
                  | Connection_reset
                  | End_of_file
                  | Unknown )
              } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
      | Some (ProviderTerminal _ | ProviderFailure _)
      | None -> false)
  ; holds "classify_network_exn: typed Eio timeout" (fun () ->
      match
        classify_network_exn
          (eio_exn (Eio.Exn.X (Eio_unix.Unix_error (Unix.ETIMEDOUT, "connect", ""))))
      with
      | Some (NetworkError { kind = Timeout; _ }) -> true
      | Some (HttpError _ | NetworkError
              { message = _
              ; kind =
                  ( Connection_refused
                  | Dns_failure
                  | Unreachable
                  | Tls_error
                  | Local_resource_exhaustion
                  | Connection_reset
                  | End_of_file
                  | Unknown )
              } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
      | Some (ProviderTerminal _ | ProviderFailure _)
      | None -> false)
  ; holds "classify_network_exn: typed Eio Unix backend resource exhaustion" (fun () ->
      match
        classify_network_exn
          (eio_exn (Eio.Exn.X (Eio_unix.Unix_error (Unix.EMFILE, "socket", ""))))
      with
      | Some (NetworkError { kind = Local_resource_exhaustion; _ }) -> true
      | Some (HttpError _ | NetworkError
              { message = _
              ; kind =
                  ( Connection_refused
                  | Dns_failure
                  | Unreachable
                  | Tls_error
                  | Timeout
                  | Connection_reset
                  | End_of_file
                  | Unknown )
              } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
      | Some (ProviderTerminal _ | ProviderFailure _)
      | None -> false)
  ; holds "classify_network_exn: text-only Sys_error is not transport evidence" (fun () ->
      classify_network_exn (Sys_error "Connection refused") = None)
  ; holds "classify_network_exn: message-only Failure is not transport evidence" (fun () ->
      classify_network_exn (Failure "Connection refused") = None)
  ; holds "https_init_error_network_kind: empty trust anchors are TLS" (fun () ->
      https_init_error_network_kind
        (Api_common.Ca_certs_unavailable "ca-certs: empty trust anchors")
      = Tls_error)
  ; holds "https_init_error_network_kind: TLS config remains TLS" (fun () ->
      https_init_error_network_kind (Api_common.Tls_config_unavailable "unsupported protocol")
      = Tls_error)
  ; holds "classify_network_exn: plain Tls_alert is Tls_error" (fun () ->
      match classify_network_exn (Tls_eio.Tls_alert Tls.Packet.HANDSHAKE_FAILURE) with
      | Some (NetworkError { kind = Tls_error; _ }) -> true
      | Some (HttpError _ | NetworkError
              { message = _
              ; kind =
                  ( Connection_refused
                  | Dns_failure
                  | Unreachable
                  | Timeout
                  | Local_resource_exhaustion
                  | Connection_reset
                  | End_of_file
                  | Unknown )
              } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
      | Some (ProviderTerminal _ | ProviderFailure _)
      | None -> false)
  ; holds "classify_network_exn: plain Tls_failure is Tls_error" (fun () ->
      match classify_network_exn (Tls_eio.Tls_failure (`Fatal `No_application_protocol)) with
      | Some (NetworkError { kind = Tls_error; _ }) -> true
      | Some (HttpError _ | NetworkError
              { message = _
              ; kind =
                  ( Connection_refused
                  | Dns_failure
                  | Unreachable
                  | Timeout
                  | Local_resource_exhaustion
                  | Connection_reset
                  | End_of_file
                  | Unknown )
              } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
      | Some (ProviderTerminal _ | ProviderFailure _)
      | None -> false)
  ; holds "classify_network_exn: unknown backend printer text does not classify" (fun () ->
      let module Test_backend = struct
        type Eio.Exn.Backend.t += Tls_socket_closed_test

        let () =
          Eio.Exn.Backend.register_pp (fun f -> function
            | Tls_socket_closed_test ->
              Format.pp_print_string f "TLS_socket_closed";
              true
            | _ -> false)
        ;;
      end
      in
      match
        classify_network_exn (eio_exn (Eio.Exn.X Test_backend.Tls_socket_closed_test))
      with
      | Some (NetworkError { kind = Unknown; _ }) -> true
      | Some (HttpError _ | NetworkError
              { message = _
              ; kind =
                  ( Connection_refused
                  | Dns_failure
                  | Unreachable
                  | Tls_error
                  | Timeout
                  | Local_resource_exhaustion
                  | Connection_reset
                  | End_of_file )
              } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
      | Some (ProviderTerminal _ | ProviderFailure _)
      | None -> false)
  ; holds "classify_network_exn: Multiple_io prefers non-retryable kind" (fun () ->
      match
        classify_network_exn
          (multiple_io_exn
             [ Eio.Exn.X (Eio_unix.Unix_error (Unix.ETIMEDOUT, "connect", ""))
             ; Eio.Exn.X (Eio_unix.Unix_error (Unix.EMFILE, "socket", ""))
             ])
      with
      | Some (NetworkError { kind = Local_resource_exhaustion; _ }) -> true
      | Some (HttpError _ | NetworkError
              { message = _
              ; kind =
                  ( Connection_refused
                  | Dns_failure
                  | Unreachable
                  | Tls_error
                  | Timeout
                  | Connection_reset
                  | End_of_file
                  | Unknown )
              } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
      | Some (ProviderTerminal _ | ProviderFailure _)
      | None -> false)
  ; holds "classify_network_exn: Multiple_io falls back to first known kind" (fun () ->
      match
        classify_network_exn
          (multiple_io_exn
             [ Eio.Exn.X (Eio_unix.Unix_error (Unix.EPIPE, "write", ""))
             ; Eio.Exn.X (Eio_unix.Unix_error (Unix.ETIMEDOUT, "connect", ""))
             ])
      with
      | Some (NetworkError { kind = End_of_file; _ }) -> true
      | Some (HttpError _ | NetworkError
              { message = _
              ; kind =
                  ( Connection_refused
                  | Dns_failure
                  | Unreachable
                  | Tls_error
                  | Timeout
                  | Local_resource_exhaustion
                  | Connection_reset
                  | Unknown )
              } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
      | Some (ProviderTerminal _ | ProviderFailure _)
      | None -> false)
  ; holds "classify_network_exn: Multiple_io keeps a leading reset as a known kind" (fun () ->
      match
        classify_network_exn
          (multiple_io_exn
             [ Eio.Exn.X (Eio_unix.Unix_error (Unix.ECONNRESET, "read", ""))
             ; Eio.Exn.X (Eio_unix.Unix_error (Unix.ECONNREFUSED, "connect", ""))
             ])
      with
      | Some (NetworkError { kind = Connection_reset; _ }) -> true
      | Some (HttpError _ | NetworkError
              { message = _
              ; kind =
                  ( Connection_refused
                  | Dns_failure
                  | Unreachable
                  | Tls_error
                  | Timeout
                  | Local_resource_exhaustion
                  | End_of_file
                  | Unknown )
              } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
      | Some (ProviderTerminal _ | ProviderFailure _)
      | None -> false)
  (* ENETDOWN read as Unknown until #52045, and a composite dropped it. It now
     names a missing route, so a leading one is the first known kind and wins
     over a later reset, as any known kind does. *)
  ; holds "classify_network_exn: Multiple_io keeps a leading no-route errno as a known kind" (fun () ->
      match
        classify_network_exn
          (multiple_io_exn
             [ Eio.Exn.X (Eio_unix.Unix_error (Unix.ENETDOWN, "connect", ""))
             ; Eio.Exn.X (Eio_unix.Unix_error (Unix.ECONNRESET, "read", ""))
             ])
      with
      | Some (NetworkError { kind = Unreachable; _ }) -> true
      | Some (HttpError _ | NetworkError
              { message = _
              ; kind =
                  ( Connection_refused
                  | Dns_failure
                  | Tls_error
                  | Timeout
                  | Local_resource_exhaustion
                  | Connection_reset
                  | End_of_file
                  | Unknown )
              } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
      | Some (ProviderTerminal _ | ProviderFailure _)
      | None -> false)
  ; holds "classify_network_exn: Multiple_io does not prefer a reset over a refusal" (fun () ->
      match
        classify_network_exn
          (multiple_io_exn
             [ Eio.Exn.X (Eio_unix.Unix_error (Unix.ECONNREFUSED, "connect", ""))
             ; Eio.Exn.X (Eio_unix.Unix_error (Unix.ECONNRESET, "read", ""))
             ])
      with
      | Some (NetworkError { kind = Connection_refused; _ }) -> true
      | Some (HttpError _ | NetworkError
              { message = _
              ; kind =
                  ( Dns_failure
                  | Unreachable
                  | Tls_error
                  | Timeout
                  | Local_resource_exhaustion
                  | Connection_reset
                  | End_of_file
                  | Unknown )
              } | Connect_failed _ | TimeoutError _ | AcceptRejected _)
      | Some (ProviderTerminal _ | ProviderFailure _)
      | None -> false)
  ]
;;

let suites = [ "http_error", rules ]

open Result.Syntax

type connection = Http_client_cache.connection

(* ── Connection cache ──────────────────────────────────────── *)

(* [tls_config] belongs to the cache because a parked connection was verified
   under it: a request that leased the connection under another trust
   configuration would skip that configuration's check. *)
type cache =
  { pool : Http_client_cache.t
  ; tls_config : Tls.Config.client option
  }

type cache_close_counts = Http_client_cache.close_counts =
  { request_failed : int
  ; request_not_delivered : int
  ; not_persistent : int
  ; body_not_drained : int
  ; transport_ended : int
  }

type cache_stats = Http_client_cache.stats =
  { idle_per_host : (string * int) list
  ; total_idle : int
  ; reuse_count_total : int
  ; create_count_total : int
  ; closed_total : cache_close_counts
  ; closed_after_reuse : cache_close_counts
  }

let create_cache ~sw ~mono_clock ?max_idle_per_host ?idle_ttl_seconds ?tls_config () =
  { pool =
      Http_client_cache.create ~sw ~mono_clock ?max_idle_per_host ?idle_ttl_seconds ()
  ; tls_config
  }
;;

let cache_stats cache = Http_client_cache.stats cache.pool

let cache_key_of_origin (origin : Http_request_url.validated_uri) : Http_client_cache.Key.t =
  { Http_client_cache.Key.scheme = Http_request_url.http_scheme_to_string origin.Http_request_url.scheme
  ; host = origin.Http_request_url.host
  ; port = origin.Http_request_url.port
  }
;;

(** Resolve [origin] and prepare the TLS wrapper if needed.
    The result is reused by both one-shot clients and cached connections. *)
let resolve_origin ?tls_config net (origin : Http_request_url.validated_uri) =
  let net = (net :> [ `Generic ] Eio.Net.ty Eio.Resource.t) in
  let service = Int.to_string origin.Http_request_url.port in
  let* addresses =
    try
      match Eio.Net.getaddrinfo_stream ~service net origin.Http_request_url.host with
      | (_ :: _ as addresses) -> Ok addresses
      | [] ->
        Error
          (Http_error.Connect_failed
             { message = Printf.sprintf "failed to resolve hostname: %s" origin.Http_request_url.host
             ; kind = Http_error.Dns_failure
             })
    with
    | exn -> Http_error.connection_failure exn (Printexc.get_raw_backtrace ())
  and* tls_wrap =
    match origin.Http_request_url.scheme with
    | Http_request_url.Https ->
      let safe_url = Api_common.sanitize_url_for_log origin.Http_request_url.url in
      let wrap_error reason =
        Http_error.Connect_failed
          { message =
              Printf.sprintf
                "HTTPS requested but TLS not available for %s: %s"
                safe_url
                (Api_common.https_init_error_to_string reason)
          ; kind = Http_error.https_init_error_network_kind reason
          }
      in
      let* wrap =
        Result.map_error wrap_error (Api_common.make_https_result ?tls_config ())
      in
      let+ peer =
        Result.map_error
          (fun reason ->
             Http_error.Connect_failed
               { message =
                   Printf.sprintf
                     "https host %S of %s is neither an address nor a host name; the \
                      certificate cannot be checked against it: %s"
                     origin.Http_request_url.host
                     safe_url
                     reason
               ; kind = Http_error.Tls_error
               })
          (Api_common.tls_peer_of_host origin.Http_request_url.host)
      in
      Some (wrap peer)
    | Http_request_url.Http -> Ok None
  in
  Ok (net, addresses, tls_wrap)
;;

(** Create a single transport connection bound to [sw]. This is the unit
    stored in the connection cache and reused across requests.

    Every failure to open the connection — name lookup, TLS setup, TCP connect,
    TLS handshake — is [Connect_failed]: no byte of a request was written yet
    (RFC #52028 §2.3). A deadline and a reserved exception (cancellation) are
    raised again for their owners. *)
let make_connection ?tls_config ~sw ~net ~origin () : (connection, Http_error.http_error) result =
  let* net, addresses, tls_wrap = resolve_origin ?tls_config net origin in
  try
    let sock = Tcp_address_race.connect ~sw ~net addresses in
    let conn : connection =
      try
        match tls_wrap with
        | Some wrap -> (wrap sock :> connection)
        | None -> (sock :> connection)
      with exn ->
        let bt = Printexc.get_raw_backtrace () in
        Eio.Resource.close sock;
        Printexc.raise_with_backtrace exn bt
    in
    Diag.debug
      "http_client"
      "make_connection: new connection for %s"
      (Api_common.sanitize_url_for_log origin.Http_request_url.url);
    Ok conn
  with
  | exn -> Http_error.connection_failure exn (Printexc.get_raw_backtrace ())
;;

(* True when the transport itself named the peer's close: an errno that
   [classify_unix_error] sends to [Connection_reset] or [End_of_file]. The
   default [classify_eio_error] gives a reset whose backend error is not an
   errno (tls-eio's [Tls_socket_closed], which tls_eio.mli does not export) is
   a guess. A guess does not count: [Request_wire.Not_delivered] is the fact
   that later lets a request be sent again (RFC-0492 §3.3 condition 2). *)
let backend_named_peer_close backend =
  match Http_error.classify_eio_backend_error ~phase:Http_error.Opened backend with
  | Some (Http_error.Connection_reset | Http_error.End_of_file) -> true
  | Some
      ( Http_error.Connection_refused
      | Http_error.Dns_failure
      | Http_error.Unreachable
      | Http_error.Tls_error
      | Http_error.Timeout
      | Http_error.Local_resource_exhaustion
      | Http_error.Unknown )
  | None -> false
;;

let transport_named_peer_close = function
  | Unix.Unix_error (code, _, _) ->
    (match Http_error.classify_unix_error ~phase:Http_error.Opened code with
     | Http_error.Connection_reset | Http_error.End_of_file -> true
     | Http_error.Connection_refused
     | Http_error.Dns_failure
     | Http_error.Unreachable
     | Http_error.Tls_error
     | Http_error.Timeout
     | Http_error.Local_resource_exhaustion
     | Http_error.Unknown -> false)
  | Eio.Io (Eio.Net.E net_error, _) ->
    (match net_error with
     | Eio.Net.Connection_reset backend -> backend_named_peer_close backend
     | Eio.Net.Connection_failure _ -> false)
  | Eio.Io (Eio.Exn.X backend, _) -> backend_named_peer_close backend
  | _ -> false
;;

(* The reason a request that failed before it had an answer ends its
   connection. A request is [Request_not_delivered] only on the evidence of
   [Request_wire.delivery]; every other failure may have reached the server. *)
let failure_close_reason wire : Reuse_verdict.close_reason =
  match Request_wire.delivery ~names_peer_close:transport_named_peer_close wire with
  | Request_wire.Not_delivered -> Request_not_delivered
  | Request_wire.Possibly_delivered -> Request_failed
;;

(* The peer closed and something upstream reported it as prose.

   cohttp-eio reads the response through the flow above, and on a closed
   connection [Io.Response.read] answers [`Eof], which it turns into
   [Failure "connection closed by peer"] (cohttp-eio/client.ml:60).
   [classify_network_exn] declines to read that message — inventing a network
   kind from prose is how a classifier starts guessing — so the exception used
   to escape [with_post_stream] entirely. It then reached the runtime runner's
   outermost handler and was recorded as [internal_unhandled_exception], an
   internal defect. It is not one: the socket ended. masc counts that against
   the keeper's crash threshold, so a provider hanging up walked keepers toward
   termination (masc#29951; 185 occurrences over 2026-08-18/20/24).

   The evidence here is structural, not textual. [Tracked_connection] routes
   every transport read through one [single_read], and nothing but a real
   [End_of_file] on the socket sets the flag, so a set flag at the moment an
   unclassified exception surfaces means the read that failed is the close. The
   original exception text is kept as the message. *)
let eof_error exn =
  Http_error.NetworkError { message = Printexc.to_string exn; kind = Http_error.End_of_file }
;;

(* {!Http_error.connection_failure} reads an exception raised while a
   connection was opening; this reads one raised while a request was using it.
   Once the transport has reported end of file, an exception the classifier
   does not know is that close. A cancellation after it is still a
   cancellation. *)
let request_failure ~transport_eof_seen exn backtrace =
  Reserved_exn.reraise_if_reserved exn;
  match Http_error.classify_network_exn exn with
  | Some error -> Error error
  | None when !transport_eof_seen -> Error (eof_error exn)
  | None -> Printexc.raise_with_backtrace exn backtrace
;;

(* A cohttp client whose requests all go over [conn]. [wire] records what
   this request's reads and writes on [conn] showed: whether a read met the
   transport's end of file, whether a write raised, how many response bytes
   came back. *)
let tracked_client ~wire conn =
  let tracked = Tracked_connection.track ~wire conn in
  Cohttp_eio.Client.make_generic (fun ~sw:_ _uri -> tracked)
;;

(* A request's connection: opened for this request alone, or leased from a
   cache. [end_connection] ends either: a one-shot connection cannot be
   parked, and a leased one ends through its cache's [release]. *)
type held_connection =
  | One_shot of connection
  | Leased of Http_client_cache.lease

let held_flow = function
  | One_shot connection -> connection
  | Leased lease -> Http_client_cache.lease_connection lease
;;

(* Bound while requests must not go out on a parked connection. *)
let new_connections : unit Eio.Fiber.key = Eio.Fiber.create_key ()

let with_new_connections f = Eio.Fiber.with_binding new_connections () f

let open_connection cache ~sw ~net ~origin =
  match cache with
  | None ->
    let* connection = make_connection ~sw ~net ~origin () in
    Ok (One_shot connection)
  | Some { pool; tls_config } ->
    let checkout =
      match Eio.Fiber.get new_connections with
      | Some () -> Http_client_cache.checkout_new
      | None -> Http_client_cache.checkout
    in
    let* lease =
      checkout pool (cache_key_of_origin origin) ~create:(fun ~sw ->
        make_connection ?tls_config ~sw ~net ~origin ())
    in
    Ok (Leased lease)
;;

(** Ends a request's connection. A leased one goes back through [verdict]
    (RFC-0492 §3.2); one opened for the request alone is closed. *)
let end_connection held verdict =
  match held with
  | One_shot connection -> Eio.Resource.close connection
  | Leased lease -> Http_client_cache.release lease verdict
;;

(** Run [f client] over a connection leased from [cache], or opened for this
    request alone when [cache] is omitted. The connection ends through
    {!end_connection} either way.

    [f] receives the caller switch and [transport_eof_seen], which is set
    once a read of the connection met the transport's end of file, and
    returns its result with the {!Reuse_verdict.t} for the exchange it read.
    [Error] and exceptions close the connection as [Request_not_delivered]
    when a write call raised an error the transport named as the peer's close
    and no response byte came back ({!Request_wire.delivery}), and as
    [Request_failed] otherwise. A connection whose transport reported end of
    file closes as [Transport_ended] even when [f] answered: a body with no
    declared length ends at the peer's close. An exception raised after that
    end of file is the peer's close, and is returned as {!eof_error}. *)
let with_client ?cache ~sw ~net ~origin f =
  let* conn = open_connection cache ~sw ~net ~origin in
  let wire = Request_wire.create () in
  let eof_seen = Request_wire.eof_seen wire in
  let client = tracked_client ~wire (held_flow conn) in
  let verdict = ref (Reuse_verdict.Close Request_failed) in
  Fun.protect
    ~finally:(fun () ->
      try end_connection conn !verdict with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn ->
        Diag.warn "http_client" "with_client cleanup failed: %s" (Printexc.to_string exn))
    (fun () ->
       match f ~sw ~transport_eof_seen:eof_seen client with
       | Ok (result, reuse) ->
         verdict := if !eof_seen then Close Transport_ended else reuse;
         Ok result
       | Error error ->
         verdict := Close (failure_close_reason wire);
         Error error
       | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
       | exception exn ->
         let backtrace = Printexc.get_raw_backtrace () in
         verdict := Close (failure_close_reason wire);
         request_failure ~transport_eof_seen:eof_seen exn backtrace)
;;

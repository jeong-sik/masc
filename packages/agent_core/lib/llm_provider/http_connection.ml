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

let%test "cache_key_of_origin resolves https port 443 once" =
  match Http_request_url.parse_uri "https://example.com/path" with
  | Ok origin ->
    cache_key_of_origin origin
    = { Http_client_cache.Key.scheme = "https"; host = "example.com"; port = 443 }
  | Error _ -> false
;;

let%test "cache_key_of_origin resolves http port 80 once" =
  match Http_request_url.parse_uri "http://example.com/path" with
  | Ok origin ->
    cache_key_of_origin origin
    = { Http_client_cache.Key.scheme = "http"; host = "example.com"; port = 80 }
  | Error _ -> false
;;

let%test "cache_key_of_origin preserves explicit port" =
  match Http_request_url.parse_uri "https://example.com:8443/path" with
  | Ok origin -> (cache_key_of_origin origin).Http_client_cache.Key.port = 8443
  | Error _ -> false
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

(* A provider request body is megabytes of JSON. cohttp-eio copies it into the
   connection's write buffer in one go, and the buffer's flusher then hands
   everything that accumulated to one write, which TLS encrypts without
   suspending: one request held its domain for the whole encryption (64-125 ms
   at a time on a live server). A write is passed down this many bytes at a
   time, and the flusher yields between slices so the other fibers on the
   domain run. The bytes on the wire and their order are unchanged.

   The slicing sits in the flusher, not in the body source. cohttp-eio closes
   the write buffer as soon as it has read the response head, and the fiber
   copying the body would then write to a closed buffer if it had suspended
   mid-copy. The flusher drains what is buffered after the close. *)
let request_slice_bytes = 65_536

(* The leading [limit] bytes of [buffers]; [limit] is positive. *)
let rec leading_bytes limit = function
  | [] -> []
  | buffer :: rest ->
    let length = Cstruct.length buffer in
    if length >= limit
    then [ Cstruct.sub buffer 0 limit ]
    else buffer :: leading_bytes (limit - length) rest
;;

(* A connection's bytes from its final response on.

   A server may send interim 1xx responses before the final one, and a client
   has to read past them (RFC 9110 §15.2). cohttp-eio hands back the first
   response head it reads and drops the buffer the rest arrived in, so the
   final response cannot be read after it. The interim heads are taken off
   here, below cohttp-eio. cohttp's own response reader parses each head. A
   1xx head ends at its header section and carries no content, so it is
   dropped whole, and everything from the first other head on is passed up
   unchanged. 101 (Switching Protocols) is the last HTTP message on its
   connection, so it is passed up as the answer.

   The reader buffers ahead of the head it parses. [read_to_final_head] keeps
   every byte the reader pulled, so the bytes from the final head on are
   passed up before the connection is read again. *)
module Final_response_bytes = struct
  module Response_io = Cohttp.Response.Private.Make (Cohttp_eio.Private.IO)

  type state =
    | Before_final_head
    | From_final_head of Cstruct.t (* read from the connection, not yet passed up *)

  type t =
    { read : Cstruct.t -> int
    ; mutable state : state
    }

  let create read = { read; state = Before_final_head }

  let is_interim response =
    match Http.Response.status response with
    | `Switching_protocols -> false
    | status ->
      let code = Http.Status.to_int status in
      code >= 100 && code < 200
  ;;

  let max_head_bytes = 256 * 1024
  let max_interim_responses = 16

  (* A final head that is cut short, and bytes that are not HTTP, are passed
     up as they arrived: cohttp-eio reads them again and reports them as it
     did before. After an interim head that is cut short nothing is left to
     pass up, and cohttp-eio meets the end of file. *)
  let read_to_final_head read =
    let pulled = Buffer.create 0 in
    let module Pulled = struct
      type t = unit

      let read_methods = []

      let single_read () buffer =
        let count = read buffer in
        if Buffer.length pulled + count > max_head_bytes
        then raise (Http_error.Response_head_too_large { limit_bytes = max_head_bytes });
        Buffer.add_string pulled (Cstruct.to_string ~len:count buffer);
        count
      ;;
    end
    in
    let source = Eio.Resource.T ((), Eio.Flow.Pi.source (module Pulled)) in
    let input = Eio.Buf_read.of_flow ~max_size:max_head_bytes source in
    let rec final_head_offset ~interim_count () =
      let offset = Eio.Buf_read.consumed_bytes input in
      match Response_io.read input with
      | `Ok response when is_interim response ->
        if interim_count >= max_interim_responses
        then raise (Http_error.Too_many_interim_responses { limit = max_interim_responses })
        else final_head_offset ~interim_count:(interim_count + 1) ()
      | `Ok _ | `Eof | `Invalid _ -> offset
      | exception Eio.Buf_read.Buffer_limit_exceeded ->
        raise (Http_error.Response_head_too_large { limit_bytes = max_head_bytes })
    in
    let offset = final_head_offset ~interim_count:0 () in
    Cstruct.of_string ~off:offset (Buffer.contents pulled)
  ;;

  let single_read t buffer =
    let pulled =
      match t.state with
      | Before_final_head -> read_to_final_head t.read
      | From_final_head pulled -> pulled
    in
    if Cstruct.is_empty pulled
    then (
      t.state <- From_final_head pulled;
      t.read buffer)
    else (
      let count = min (Cstruct.length pulled) (Cstruct.length buffer) in
      Cstruct.blit pulled 0 buffer 0 count;
      t.state <- From_final_head (Cstruct.shift pulled count);
      count)
  ;;
end

(* Everything [Final_response_bytes] passes up when the connection delivers
   [arrivals] one read at a time and then ends. Only the [let%test] blocks
   below name it, and the release profile strips those, so there it is an
   unused top-level value -- warning 32, which that profile raises to an
   error. This is the same shape f9ed390a91 fixed before. *)
let passed_up_from arrivals =
  let arrivals = ref arrivals in
  let read buffer =
    match !arrivals with
    | [] -> raise End_of_file
    | arrival :: rest ->
      arrivals := rest;
      Cstruct.blit_from_string arrival 0 buffer 0 (String.length arrival);
      String.length arrival
  in
  let final_response = Final_response_bytes.create read in
  let passed_up = Buffer.create 0 in
  let buffer = Cstruct.create 4096 in
  let rec drain () =
    let count = Final_response_bytes.single_read final_response buffer in
    Buffer.add_string passed_up (Cstruct.to_string ~len:count buffer);
    drain ()
  in
  try drain () with
  | End_of_file -> Buffer.contents passed_up
[@@warning "-32"]
;;

let%test "interim heads are dropped wherever the connection splits its bytes" =
  let final = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok" in
  let interim =
    "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 103 Early Hints\r\nLink: </a>\r\n\r\n"
  in
  let wire = interim ^ final in
  let split_at position =
    [ String.sub wire 0 position
    ; String.sub wire position (String.length wire - position)
    ]
  in
  List.for_all
    (fun position -> String.equal (passed_up_from (split_at position)) final)
    (List.init (String.length wire - 1) (fun index -> index + 1))
  && String.equal (passed_up_from [ interim; final ]) final
  && String.equal (passed_up_from [ wire ]) final
;;

let%test "a response that is not interim is passed up as it arrived" =
  let unchanged wire = String.equal (passed_up_from [ wire ]) wire in
  unchanged "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n\r\n"
  && unchanged "HTTP/1.1 200 OK\r\n\r\nHTTP/1.1 103 Early Hints\r\n\r\n"
  && unchanged "HTTP/1.1 200 OK\r\nContent-Le"
  && unchanged "not http"
  && String.equal (passed_up_from [ "HTTP/1.1 103 Early Hints\r\nLink: <" ]) ""
  && String.equal (passed_up_from []) ""
;;

let track_connection ~wire connection =
  let eof_seen = Request_wire.eof_seen wire in
  let module Flow = struct
    type t = unit

    (* Expose no alternate read path: every transport read must pass through
       [transport_read] below so raw EOF cannot bypass the observation. *)
    let read_methods = []

    let transport_read buffer =
      match Eio.Flow.single_read connection buffer with
      | count ->
        Request_wire.bytes_read wire count;
        count
      | exception End_of_file ->
        eof_seen := true;
        raise End_of_file
    ;;

    let final_response = Final_response_bytes.create transport_read
    let single_read () buffer = Final_response_bytes.single_read final_response buffer

    (* Every write passes through here so an error a write raises is seen
       where it is raised, not guessed from the exception that finally
       escapes (tls-eio stores an error from one side and raises it again on
       the other). Cancellation is not a write failure. *)
    let observed_write write =
      Request_wire.write_began wire;
      try write () with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn ->
        let backtrace = Printexc.get_raw_backtrace () in
        Request_wire.write_raised wire exn;
        Printexc.raise_with_backtrace exn backtrace
    ;;

    (* The previous call left part of its batch unwritten, so this call
       continues it. The yield comes before the write: a cancellation there
       leaves this call with nothing written. *)
    let batch_continues = ref false

    let single_write () buffers =
      if !batch_continues then Eio.Fiber.yield ();
      let slice = leading_bytes request_slice_bytes buffers in
      let written =
        observed_write (fun () -> Eio.Flow.single_write connection slice)
      in
      batch_continues := written < Cstruct.lenv buffers;
      written
    ;;

    let copy () ~src = observed_write (fun () -> Eio.Flow.copy src connection)
    let shutdown () command = Eio.Flow.shutdown connection command
  end
  in
  let operations =
    Eio.Resource.handler
      (Eio.Resource.H (Eio.Resource.Close, fun () -> Eio.Resource.close connection)
       :: Eio.Resource.bindings (Eio.Flow.Pi.two_way (module Flow)))
  in
  Eio.Resource.T ((), operations)
;;


let%test "a large write reaches the connection in slices with a yield between them" =
  Eio_main.run
  @@ fun _env ->
  (* A fiber that only yields takes one turn each time the fiber beside it
     yields, so its turn count is the other fiber's yield count. *)
  let turns_beside work =
    let finished = ref false in
    let turns = ref 0 in
    Eio.Fiber.both
      (fun () ->
         work ();
         finished := true)
      (fun () ->
         while not !finished do
           incr turns;
           Eio.Fiber.yield ()
         done);
    !turns in
  let writes = ref [] in
  let received = Buffer.create 0 in
  let module Peer = struct
    type t = unit

    let read_methods = []
    let single_read () _ = raise End_of_file

    let single_write () buffers =
      writes := Cstruct.lenv buffers :: !writes;
      List.iter
        (fun buffer -> Buffer.add_string received (Cstruct.to_string buffer))
        buffers;
      Cstruct.lenv buffers
    ;;

    let copy () ~src = Eio.Flow.Pi.simple_copy ~single_write () ~src
    let shutdown () _ = ()
  end
  in
  let connection : connection =
    Eio.Resource.T
      ( ()
      , Eio.Resource.handler
          (Eio.Resource.H (Eio.Resource.Close, fun () -> ())
           :: Eio.Resource.bindings (Eio.Flow.Pi.two_way (module Peer))) )
  in
  let tracked = track_connection ~wire:(Request_wire.create ()) connection in
  let slices = 4 in
  let payload =
    String.init ((slices * request_slice_bytes) + 5) (fun i -> Char.chr (i mod 251))
  in
  let turns =
    turns_beside (fun () -> Eio.Flow.write tracked [ Cstruct.of_string payload ])
  in
  String.equal (Buffer.contents received) payload
  && List.for_all (fun length -> length <= request_slice_bytes) !writes
  && List.length !writes = slices + 1
  && turns >= slices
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

   The evidence here is structural, not textual. [track_connection] routes
   every transport read through one [single_read], and nothing but a real
   [End_of_file] on the socket sets the flag, so a set flag at the moment an
   unclassified exception surfaces means the read that failed is the close. The
   original exception text is kept as the message. *)
let eof_error exn =
  Http_error.NetworkError { message = Printexc.to_string exn; kind = Http_error.End_of_file }
;;

(* A cohttp client whose requests all go over [conn]. [wire] records what
   this request's reads and writes on [conn] showed: whether a read met the
   transport's end of file, whether a write raised, how many response bytes
   came back. *)
let tracked_client ~wire conn =
  let tracked = track_connection ~wire conn in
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
         verdict := Close (failure_close_reason wire);
         (match Http_error.classify_network_exn exn with
          | Some error -> Error error
          | None when !eof_seen -> Error (eof_error exn)
          | None -> raise exn))
;;

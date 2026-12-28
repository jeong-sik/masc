let stream_path = "/api/v1/dashboard/logs/stream"

type frame =
  { reset : bool
  ; entries : Log.Ring.entry list
  ; ring_bounds : Log.Ring.bounds
  ; after : int
  }

(* The entries the query selects that are newer than [after] and older than
   the sequence handed out next when the read starts, newest first. A frame
   resets the client's list when it has no cursor, when the ring evicted
   entries the client never got, or when more entries matched than the query
   takes: the client then holds the newest page, as a fresh read would give.
   [after] is the cursor for the next frame, whether or not any entry matched. *)
let next_frame (query : Server_logs_query.t) ~after =
  let ring_bounds = Log.Ring.bounds () in
  let upto = ring_bounds.total in
  let reset_cursor =
    match after with
    | None -> true
    | Some seq -> seq < ring_bounds.start_seq - 1 || seq >= upto
  in
  let since_seq = if reset_cursor then None else after in
  let entries =
    Server_logs_query.read
      { query with limit = query.limit + 1; since_seq; before_seq = Some upto }
  in
  let overflow = List.length entries > query.limit in
  let entries = if overflow then List.take query.limit entries else entries in
  let reset = reset_cursor || overflow in
  { reset; entries; ring_bounds; after = upto - 1 }
;;

let frame_json ~config (query : Server_logs_query.t) frame =
  match Server_logs_query.to_json ~config query ~ring_bounds:frame.ring_bounds frame.entries with
  | `Assoc fields -> `Assoc (("reset", `Bool frame.reset) :: fields)
  | other -> `Assoc [ "reset", `Bool frame.reset; "payload", other ]
;;

let worth_sending frame =
  frame.reset
  ||
  match frame.entries with
  | [] -> false
  | _ :: _ -> true
;;

let serve ~sw ~clock ~encode ~(query : Server_logs_query.t) reqd =
  let response =
    Httpun.Response.create ~headers:(Server_observer_instance.response_headers ()) `OK
  in
  (* A frame waits until its bytes reach the socket, so a client that stops
     reading holds the loop at its send instead of the response's buffer
     growing, and a frame the client does not take ends the stream. The loop
     writes no log entry of its own: an entry would wake it again. *)
  let sse =
    Server_sse_response.respond ~sw ~clock
      ~stalled_after_s:Server_mcp_transport_http_headers.sse_stalled_after_s
      ~flush_headers_immediately:true reqd response
  in
  (* The ring wakes the loop for every entry, also for the ones the query
     leaves out, and such a wake sends nothing. The keepalive is the
     response's own and counts from the last frame sent, so those wakes do
     not put it off. *)
  let rec deliver after =
    let frame = next_frame query ~after in
    if worth_sending frame
    then (
      match Server_sse_response.send sse (encode frame) with
      | Server_sse_response.Written -> wait frame.after
      | Closed | Stalled -> ())
    else wait frame.after
  and wait after =
    Log.Ring.await_newer_than after;
    deliver (Some after)
  in
  (* A frame that stalled is logged once: by [Server_sse_response.send] on
     HTTP/1.1, by the stream's flush bound on HTTP/2. This loop is held at
     that frame's send then, so the line wakes only the other streams. The
     response ends the loop when its client is gone: a wait for the ring is
     cancelled with the HTTP/2 stream. *)
  Server_sse_response.serve ~sw sse (fun () -> deliver query.since_seq)
;;

let add_routes ~sw ~clock router =
  router
  |> Server_route.get (Server_route.Permission Masc_domain.CanAdmin) stream_path (fun state request reqd ->
    Http_server_eio.Response.with_scoped_headers
      (Http_server_eio.Response.scoped_headers () @ Server_auth.public_read_cors_headers request) (fun () ->
    match Server_logs_query.of_request request with
    | Error json ->
      Http_server_eio.Response.json_value ~status:`Bad_request ~request json reqd
    | Ok query ->
      (match Server_observer_instance.admit request with
       | Error refusal -> Server_observer_instance.refuse refusal reqd
       | Ok () ->
         let config = Mcp_server.workspace_config state in
         serve ~sw ~clock ~query reqd
           ~encode:(fun frame -> Sse_wire.format_event_yojson (frame_json ~config query frame)))))
;;

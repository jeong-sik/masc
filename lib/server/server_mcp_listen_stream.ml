(* A notification keeps the stream open; the messages the server sends when
   it ends the subscription are the last thing written. *)
type frame =
  | Notification_frame of string
  | Closing_frames of string

let event_frame json = Sse.format_event (Yojson.Safe.to_string json)

let step = function
  | Notification_frame frame -> Server_sse_pump.Send frame
  | Closing_frames frames -> Server_sse_pump.Send_last frames
;;

let outcome_label = function
  | Server_sse_response.Written -> "written"
  | Server_sse_response.Closed -> "closed"
  | Server_sse_response.Stalled -> "stalled"
;;

let serve ~clock ~stalled_after_s ~max_queued_events ~subscription_id ~filter ~headers
    reqd =
  Eio.Switch.run (fun stream_sw ->
    let response =
      Server_sse_response.respond ~sw:stream_sw ~clock ~stalled_after_s reqd
        (Httpun.Response.create ~headers `OK)
    in
    Eio.Switch.on_release stream_sw (fun () -> Server_sse_response.close response);
    match
      Server_sse_response.send response (Server_mcp_transport_http_headers.sse_prime_event ())
    with
    | Closed | Stalled -> ()
    | Written ->
      let queue = Server_sse_pump.Queue.create ~max_queued_events in
      let source = Server_sse_pump.Queue.source queue in
      let ended = Atomic.make false in
      (* [Mcp_subscriptions.deliver] calls this from the publisher's fiber,
         which may be on another domain. [false] tells it the stream is over,
         and it drops the subscription. A push into a full queue drops the
         frame and stops the source, so the frame was queued only if the
         source has not stopped. *)
      let send delivery =
        if Atomic.get ended
        then false
        else (
          Server_sse_pump.Queue.push queue
            (match delivery with
             | Mcp_subscriptions.Notification json -> Notification_frame (event_frame json)
             | Mcp_subscriptions.Closing messages ->
               Closing_frames (String.concat "" (List.map event_frame messages)));
          not (source.stopped ()))
      in
      (match
         Mcp_subscriptions.register_after_ack ~subscription_id ~filter ~send
           ~acknowledge:(fun () ->
             send
               (Mcp_subscriptions.Notification
                  (Mcp_subscriptions.acknowledgement ~subscription_id filter)))
       with
       | None -> ()
       | Some token ->
         Eio.Switch.on_release stream_sw (fun () ->
           Atomic.set ended true;
           Mcp_subscriptions.unregister token);
         (match
            Server_sse_pump.run ~source
              ~step
              ~closed:(fun () -> Server_sse_response.await_closed response)
              ~send:(Server_sse_response.send response)
          with
          (* [Server_sse_response.send] logs a stalled frame with the request path. *)
          | Client_gone | Stalled | Finished -> ()
          | Source_stopped ->
            (* The server tears this subscription down because its client fell
               behind, so it names the listen request in a cancellation. It
               sends no completion result: notifications were dropped, and the
               client should treat the end as one to recover from. The write
               waits for this slow client at most [stalled_after_s], and only
               this stream's fiber waits. *)
            Atomic.set ended true;
            let reason =
              Printf.sprintf "the client was %d notifications behind" max_queued_events
            in
            let cancellation =
              Server_sse_response.send response
                (event_frame (Mcp_subscriptions.cancellation ~subscription_id ~reason))
            in
            Log.Server.warn "subscriptions/listen stream closed: %s (cancellation %s)"
              reason (outcome_label cancellation))))
;;

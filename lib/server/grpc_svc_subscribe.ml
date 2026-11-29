(** Subscribe server-streaming handler. *)

open Grpc_svc_common

module T = Masc_grpc_types

(** Subscribe server-streaming handler: push workspace events to the agent. *)
let subscription_id_sequence = Atomic.make 0

(** Active subscribe stream count (atomic for signal safety). *)
let active_subscribe_streams = Atomic.make 0

let handle_subscribe ~runtime_authority (bytes : string) : string Grpc_eio.Stream.t =
  let req =
    decode_request_or_raise ~rpc:"Subscribe" T.SubscribeRequest.of_bytes_result bytes
  in
  (* [since_seq] is declared as "resume from this sequence number", and this
     endpoint serves no backlog: the only thing it does with the field is seed
     the outgoing counter, so a client asking to resume from 100 gets the next
     live event labelled 101 and never learns the events between were dropped.
     Numbering that reads as continuous over a gap is worse than refusing, so
     it refuses. Replay itself is #30399; when it lands this goes away. *)
  if not (Int64.equal req.since_seq 0L)
  then
    Grpc_core.Status.raise_error
      Grpc_core.Status.Unimplemented
      (Printf.sprintf
         "Subscribe does not serve a backlog; since_seq=%Ld cannot be honoured. Send \
          since_seq=0 to stream from now, and read the missed range with the \
          workspace message tools, which do take since_seq."
         req.since_seq);
  let stream = Grpc_eio.Stream.create 64 in
  Atomic.incr active_subscribe_streams;
  Transport_metrics.set_grpc_subscribers (Atomic.get active_subscribe_streams);
  let events_count = ref 0 in
  let stream_closed = Atomic.make false in
  (* Identity belongs to this subscription occurrence, never its agent or
     wall-clock millisecond: simultaneous roots may subscribe as one agent. *)
  let sub_id = Printf.sprintf "grpc-subscribe-%d"
      (Atomic.fetch_and_add subscription_id_sequence 1) in
  let release_stream_accounting ?exn () =
    if Atomic.compare_and_set stream_closed false true
    then (
      Atomic.decr active_subscribe_streams;
      Transport_metrics.set_grpc_subscribers (Atomic.get active_subscribe_streams);
      Option.iter
        (fun err ->
           Log.Misc.warn "gRPC subscriber %s failed: %s" sub_id (Printexc.to_string err))
        exn;
      Log.Misc.info "gRPC subscriber %s cleaned up" sub_id;
      true)
    else false
  in
  let cleanup_subscriber ?exn () =
    if release_stream_accounting ?exn () then Sse.unsubscribe_external sub_id
  in
  (* Send initial event confirming subscription *)
  let init_event =
    T.Event.
      { seq = 0L
      ; event_type = "subscription_started"
      ; source_agent = "server"
      ; timestamp_ms = now_ms ()
      ; payload_json =
          Yojson.Safe.to_string
            (`Assoc
               [ "agent_name", `String req.agent_name
               ; "event_types", `List (List.map (fun s -> `String s) req.event_types)
               ])
      }
  in
  let init_bytes = T.Event.to_bytes init_event in
  Transport_metrics.inc_grpc_bytes_sent ~bytes:(String.length init_bytes);
  Grpc_eio.Stream.add stream init_bytes;
  incr events_count;
  Transport_metrics.inc_grpc_events_delivered ~delta:!events_count ();
  (* Hook into SSE broadcast mechanism for real-time event push.
     External subscriber receives formatted SSE event strings on every
     Sse.broadcast/broadcast_to call, converts them to gRPC Event messages,
     and pushes into the gRPC response stream.

     IMPORTANT: The callback runs synchronously inside broadcast_impl,
     so it MUST NOT block. We use Grpc_eio.Stream.length to check
     capacity before adding. If the stream is full or closed, the event
     is dropped and the subscriber auto-unregisters. *)
  (* Refused above unless zero, so this is always 1: the stream starts at the
     first event it actually carries. *)
  let seq_counter = Atomic.make (Int64.to_int req.since_seq + 1) in
  (* Read once per subscribe so existing streams are not disturbed
     mid-flight by a config change; newly-subscribing clients pick up
     the new value. *)
  let max_buffer = stream_max_buffer () in
  (* Server-side filtering on the payload's ["type"]: an empty request list
     means everything, as before. Filtered events never consume a sequence
     number, so delivered seqs stay gapless. *)
  let payload_type (payload : Yojson.Safe.t) =
    match payload with
    | `Assoc fields ->
      (match List.assoc_opt "type" fields with
       | Some (`String t) -> Some t
       | _ -> None)
    | _ -> None
  in
  let filtered (ev : Sse.external_event) =
    req.event_types <> []
    && (match payload_type ev.Sse.ext_payload with
        | Some t -> not (List.mem t req.event_types)
        | None -> true)
  in
  Sse.subscribe_external ~runtime_authority
    ~id:sub_id
    ~is_alive:(fun () ->
      if Atomic.get stream_closed
      then false
      else if Grpc_eio.Stream.is_closed stream
      then (
        (* Sse removes dead entries directly without calling [~callback]; release
           local stream accounting here without re-entering Sse locks. *)
        ignore (release_stream_accounting () : bool);
        false)
      else true)
    ~callback:(fun (ev : Sse.external_event) ->
      let sse_event = ev.Sse.ext_frame in
      if Atomic.get stream_closed || Grpc_eio.Stream.is_closed stream
      then
        (* Stream already gone — auto-cleanup *)
        cleanup_subscriber ()
      else if filtered ev
      then ()
      else if Grpc_eio.Stream.length stream >= max_buffer
      then (
        (* Stream buffer near-full — drop event to avoid blocking broadcast.
         Bump [masc_grpc_events_dropped_total] so the capacity pressure
         is visible to operators and the drop is not just a log line. *)
        Transport_metrics.inc_grpc_events_dropped ();
        Log.Misc.warn
          "gRPC subscriber %s: buffer full (%d), dropping event"
          sub_id
          (Grpc_eio.Stream.length stream))
      else (
        let seq = Int64.of_int (Atomic.fetch_and_add seq_counter 1) in
        let event =
          T.Event.
            { seq
            ; event_type = "sse_broadcast"
            ; source_agent = "server"
            ; timestamp_ms = now_ms ()
            ; payload_json = sse_event
            }
        in
        try
          let event_bytes = T.Event.to_bytes event in
          Transport_metrics.inc_grpc_bytes_sent ~bytes:(String.length event_bytes);
          Grpc_eio.Stream.add stream event_bytes;
          Transport_metrics.inc_grpc_events_delivered ()
        with
        | Eio.Cancel.Cancelled _ as e ->
          cleanup_subscriber ();
          raise e
        | exn -> cleanup_subscriber ~exn ()))
    ();
  (* Stream stays open; will be closed when the gRPC connection drops
     or the server shuts down. The callback auto-detects closed streams
     via Grpc_eio.Stream.is_closed and self-unsubscribes.
     The is_alive check also triggers auto-removal during broadcast. *)
  stream
;;

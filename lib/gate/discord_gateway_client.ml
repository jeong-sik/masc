(* Socket effects run on the Gateway drive. Dispatch callbacks may wait
   for application storage and are consumed separately in arrival order. *)

type intent = Discord_gateway_state.intent =
  | Guilds
  | Guild_messages
  | Message_content
  | Guild_message_reactions
  | Direct_messages
  | Direct_message_reactions

type mention_kind = Discord_gateway_state.mention_kind =
  | User_mention
  | Role_mention
  | Channel_mention

type resolved_mention = Discord_gateway_state.resolved_mention =
  { mention_id : string
  ; mention_name : string option
  ; mention_kind : mention_kind
  ; raw_mention : string
  }

type gateway_event = Discord_gateway_state.dispatched_event =
  | Ready of
      { session_id : string
      ; resume_gateway_url : string
      ; bot_user_id : string
      ; bot_user_name : string option
      ; guild_ids : string list
      }
  | Message_create of
      { channel_id : string
      ; guild_id : string option
      ; message_id : string
      ; author_id : string
      ; author_name : string option
      ; guild_nickname : string option
      ; attachments : Discord_gateway_state.inbound_attachment list
      ; rich_content : Discord_message_body.t
      ; raw_content : string
      ; resolved_mentions : resolved_mention list
      ; bot_user_id : string option
      ; mention_user_ids : string list
      ; mentions_bot : bool
      ; explicit_mentions_bot : bool
      ; replies_to_bot_with_ping : bool
      ; author_is_bot : bool
      ; author_is_user_message : bool
      ; message_reference_channel_id : string option
      ; message_reference_message_id : string option
      ; referenced_message_author_id : string option
      }
  | Reaction_add of
      { channel_id : string
      ; message_id : string
      ; guild_id : string option
      ; user_id : string
      ; reactor_name : string option
      ; emoji : string
      ; message_author_id : string option
      ; bot_user_id : string option
      }
  | Thread_tracked of
      { thread_id : string
      ; parent_channel_id : string
      }
  | Threads_bulk_tracked of
      { threads : (string * string) list
      }
  | Thread_removed of
      { thread_id : string
      }
  | Ignored of string

type trigger_policy = Discord_gateway_state.trigger_policy =
  | Mention_only
  | Mention_or_thread
  | User_only of string
  | All

let intents_bitmask = Discord_gateway_state.intents_bitmask

(* now_mono as float seconds. State machine treats it as opaque; we only
   need it monotone-increasing. *)
let now_mono env =
  let m = Eio.Time.Mono.now (Eio.Stdenv.mono_clock env) in
  Int64.to_float (Mtime.to_uint64_ns m) /. 1e9

(* ws-direct delivers complete, reassembled, UTF-8-validated text
   messages and the peer Close as typed [inbound] events (Ping/Pong are
   handled inside the endpoint), so this collapses to a two-case match. *)
let frame_to_input (inbound : Discord_wss_connection.inbound) =
  match inbound with
  | Discord_wss_connection.Message content ->
    (match Yojson.Safe.from_string content with
     | exception Yojson.Json_error msg ->
       Some (Discord_gateway_state.Frame_parse_error ("json: " ^ msg))
     | json ->
       (match Discord_gateway_state.parse_frame json with
        | Ok f -> Some (Discord_gateway_state.Frame_received f)
        | Error msg -> Some (Discord_gateway_state.Frame_parse_error msg)))
  | Discord_wss_connection.Closed { code; reason } ->
    Some (Discord_gateway_state.Wss_closed { code; reason })

let log_effect level message =
  match level with
  | `Info -> Log.Discord.info "%s" message
  | `Warn -> Log.Discord.warn "%s" message
  | `Error -> Log.Discord.error "%s" message

(* The run loop's connection state, published so presence
   derivation (Channel_gate_discord_state.connected) can read it without
   file indirection. One gateway per process (single bot token), so a
   module-level register is unambiguous. Written only by [run]'s
   state-machine step; everyone else reads. *)
let published_connection_state : Discord_gateway_state.connection_state Atomic.t
  =
  Atomic.make Discord_gateway_state.Disconnected

let connection_state () = Atomic.get published_connection_state

(* Module-level cell for the gateway's input mailbox, set by [run].
   Allows external callers to push [Status_change] inputs without
   a direct handle on the mailbox. One gateway is expected per process,
   but the release hook avoids leaving a stale stream after shutdown. *)
type 'conn drive_input =
  | Local of Discord_gateway_state.input
  | Attempt of int * Discord_gateway_state.input
  | Socket of 'conn * Discord_gateway_state.input

let input_mailbox_cell :
  (Discord_gateway_state.input -> unit) option Atomic.t =
  Atomic.make None

let set_presence (status : Discord_gateway_state.presence_status) =
  match Atomic.get input_mailbox_cell with
  | None ->
    Log.Discord.debug
      "set_presence ignored: gateway not running (status=%s)"
      (Discord_gateway_state.presence_status_to_string status)
  | Some submit -> submit (Discord_gateway_state.Status_change status)

let reader_should_continue_after_input = function
  | Discord_gateway_state.Wss_closed _ -> false
  (* The socket never came up; there is no reader to keep alive. *)
  | Discord_gateway_state.Connect_failed _ -> false
  | Discord_gateway_state.Connect_requested
  | Discord_gateway_state.Frame_received _
  | Discord_gateway_state.Frame_parse_error _
  | Discord_gateway_state.Heartbeat_tick
  | Discord_gateway_state.Heartbeat_ack_timeout
  | Discord_gateway_state.Hello_timeout
  | Discord_gateway_state.Backoff_elapsed
  | Discord_gateway_state.Status_change _ -> true

(* Named so a test can hold the one thing the step loop must not forget: the
   policy is re-read here, not at connect. Inlining this back into [step_now]
   would leave the injection unguarded — a stale policy decides quietly and
   looks exactly like a correct one. *)
let step_with_current_policy state ~trigger_policy ~now_mono input =
  Discord_gateway_state.step
    (Discord_gateway_state.with_trigger_policy state (trigger_policy ()))
    ~now_mono
    input
;;

type 'conn transport =
  { connect : sw:Eio.Switch.t -> url:string -> 'conn
  ; read : 'conn -> Discord_wss_connection.inbound
  ; send_text : 'conn -> string -> unit
  ; close : 'conn -> unit
  ; spawn : 'conn -> (unit -> unit) -> unit
  }

type delivery =
  | Triggered of gateway_event
  | Ambient of gateway_event

type dispatch_item =
  | Dispatch_batch of delivery list
  | Dispatch_stop

let delivery_of_effect : Discord_gateway_state.gateway_effect -> delivery option = function
  | Emit_event event -> Some (Triggered event)
  | Emit_ambient event -> Some (Ambient event)
  | Respond_to_interaction _ | Open_wss _ | Close_wss _ | Send_frame _ | Schedule_heartbeat _
  | Schedule_backoff _ | Log _ -> None

let mailbox_capacity = 64

let run_with_transport
      ?(hello_timeout_s = Discord_gateway_state.awaiting_hello_timeout_seconds)
      ~transport ~dispatch_capacity ~sw ~env ~token ~intents
      ~trigger_policy ~on_event ~on_interaction ~on_ambient ~on_phase_change () =
  Eio.Switch.check sw;
  Eio.Switch.run @@ fun sw ->
  let config : Discord_gateway_state.config = {
    token; intents; bot_user_id = None; trigger_policy = trigger_policy ();
  } in
  let state = ref (Discord_gateway_state.create ~config) in
  let conn_ref = ref None in
  let connect_gen = Atomic.make 0 in
  let input_mailbox = Eio.Stream.create mailbox_capacity in
  let submit_local input = Eio.Stream.add input_mailbox (Local input) in
  let published_mailbox = Some submit_local in
  let dispatches = Eio.Stream.create (dispatch_capacity + 1) in
  let dispatch_drain = ref None in
  let cancel_hello_wait : (unit -> unit) ref = ref ignore in
  let cancel_hello_timer () =
    let cancel = !cancel_hello_wait in
    cancel_hello_wait := ignore;
    cancel ()
  in
  Atomic.set input_mailbox_cell published_mailbox;
  Eio.Switch.on_release sw (fun () ->
    (* Best-effort: a newer run may have already replaced the published mailbox.
       Preserve terminal [Failed _] so status/presence still surfaces the fatal
       close reason after this gateway exits cleanly. *)
    if Atomic.compare_and_set input_mailbox_cell published_mailbox None then (
      let terminal =
        match Discord_gateway_state.state !state with
        | Discord_gateway_state.Failed _ as failed -> failed
        | Disconnected | Awaiting_hello | Identifying | Resuming
        | Connected _ | Reconnect_pending _ -> Discord_gateway_state.Disconnected
      in
      let previous = Atomic.exchange published_connection_state terminal in
      if not (Discord_gateway_state.same_phase previous terminal) then
        on_phase_change ()));
  let heartbeat_ms = ref None in
  (* The actual send clears the flag. Only the current reader acknowledges it. *)
  let heartbeat_ack_ok = Atomic.make true in
  let has_connected_before = ref false in

  let connection_is_current conn =
    match !conn_ref with
    | Some current -> current == conn
    | None -> false
  in

  let enqueue_if_current conn input =
    if connection_is_current conn then begin
      (* Record the ACK before a full mailbox can suspend this reader. *)
      (match input with
       | Discord_gateway_state.Frame_received frame when frame.op = Op_heartbeat_ack ->
         Atomic.set heartbeat_ack_ok true
       | Frame_received _ | Connect_requested | Frame_parse_error _
       | Wss_closed _ | Connect_failed _ | Heartbeat_tick | Heartbeat_ack_timeout
       | Hello_timeout | Backoff_elapsed | Status_change _ -> ());
      Eio.Stream.add input_mailbox (Socket (conn, input));
      true
    end else begin
      Log.Discord.debug
        "dropping Discord gateway input from inactive WSS connection";
      false
    end
  in

  let clock = Eio.Stdenv.clock env in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec loop () =
      (match !heartbeat_ms with
       | None ->
         Eio.Time.sleep clock 0.5
       | Some ms ->
         Eio.Time.sleep clock (float_of_int ms /. 1000.0);
         submit_local Discord_gateway_state.Heartbeat_tick);
      loop ()
    in
    loop ());

  let reader_loop conn =
    let rec loop () =
      if not (connection_is_current conn) then
        Log.Discord.debug "stopping inactive Discord gateway reader"
      (* Cancellation is how this reader is stopped, not a failure to report.
         [Discord_wss_connection.close] cancels the per-connection
         [session_sw] this fiber runs on, which is what makes the blocking
         [read] raise here. By then the closer has already cleared [conn_ref],
         so [enqueue_if_current] would drop anything added from here anyway.
         The other exits enqueue [Wss_closed] because nothing else knows the
         connection ended; this one has a closer that does. The only other way
         to reach it is the app switch going down, where the state machine is
         being torn down as well. *)
      else match transport.read conn with
      | exception Eio.Cancel.Cancelled _ -> ()
      | exception End_of_file ->
        let (_ : bool) =
          enqueue_if_current conn
            (Discord_gateway_state.Wss_closed { code = 1006; reason = "eof" })
        in
        ()
      | exception e ->
        let (_ : bool) =
          enqueue_if_current conn
            (Discord_gateway_state.Wss_closed
               { code = 1011; reason = Printexc.to_string e })
        in
        ()
      | inbound ->
        (match frame_to_input inbound with
         | Some inp ->
           if enqueue_if_current conn inp && reader_should_continue_after_input inp then
             loop ()
         | None -> loop ())
    in
    loop ()
  in

  let run_effect (eff : Discord_gateway_state.gateway_effect) =
    let open Discord_gateway_state in
    match eff with
    | Open_wss { url } ->
      Discord_observability.record_gateway_event
        ~route:Discord_observability.Control
        Discord_observability.Open_wss;
      let gen = Atomic.fetch_and_add connect_gen 1 + 1 in
      cancel_hello_timer ();
      (match !conn_ref with
       | Some old_conn ->
         log_effect `Warn
           "Open_wss while conn_ref still Some; force-closing stale connection";
         conn_ref := None;
         transport.close old_conn
       | None -> ());
      (* Arm an explicit Awaiting_hello deadline independent of heartbeat_ms so
         initial connects (before the first Op_hello) cannot stall forever on a
         silent socket or hung handshake. *)
      let hello_done, resolve_hello_done = Eio.Promise.create () in
      cancel_hello_wait := (fun () -> Eio.Promise.resolve resolve_hello_done ());
      Eio.Fiber.fork_daemon ~sw (fun () ->
        Eio.Fiber.first
          (fun () -> Eio.Promise.await hello_done)
          (fun () ->
             Eio.Time.sleep clock hello_timeout_s;
             if Atomic.get connect_gen = gen then
               Eio.Stream.add input_mailbox
                 (Attempt (gen, Discord_gateway_state.Hello_timeout)));
        `Stop_daemon);
      (* Connect off the drive loop so slow DNS/TLS handshakes never stall
         drive () and Connect_failed enqueueing cannot self-deadlock on a
         full bounded input_mailbox. *)
      Eio.Fiber.fork_daemon ~sw (fun () ->
        (match transport.connect ~sw ~url with
         | conn ->
           if Atomic.get connect_gen = gen then begin
             conn_ref := Some conn;
             transport.spawn conn (fun () -> reader_loop conn)
           end else
             transport.close conn
         | exception (Eio.Cancel.Cancelled _ as e) -> raise e
         | exception exn ->
           if Atomic.get connect_gen = gen then begin
             let reason = Printexc.to_string exn in
             log_effect `Warn
               (Printf.sprintf "WSS connect failed: %s; scheduling reconnect"
                  reason);
             Eio.Stream.add input_mailbox
               (Attempt (gen, Discord_gateway_state.Connect_failed { reason }))
           end);
        `Stop_daemon)
    | Close_wss { code; reason = _ } ->
      Discord_observability.record_gateway_close ~code;
      ignore (Atomic.fetch_and_add connect_gen 1);
      cancel_hello_timer ();
      let closing = !conn_ref in
      conn_ref := None;
      Option.iter transport.close closing
    | Send_frame f ->
      (match !conn_ref with
       | None ->
         (* Late effect after conn cleared — drop with a log instead
            of crashing the drive loop. *)
         log_effect `Warn
           (Printf.sprintf
              "Send_frame op=%d while conn_ref is None; dropping"
              (Discord_gateway_state.opcode_to_int f.op))
       | Some conn ->
         if f.op = Op_heartbeat then Atomic.set heartbeat_ack_ok false;
         let json = Discord_gateway_state.encode_frame f in
         let payload = Yojson.Safe.to_string json in
         transport.send_text conn payload)
    | Schedule_heartbeat { interval_ms } ->
      heartbeat_ms := Some interval_ms;
      (* New HELLO received (fresh connect or reconnect) — reset the
         ACK flag so the first tick in the new session sends a heartbeat
         rather than immediately triggering a timeout. *)
      Atomic.set heartbeat_ack_ok true
    | Schedule_backoff { delay_ms } ->
      Discord_observability.record_gateway_reconnect_scheduled ();
      (* Across both ordinary closes and overflow, let the current batch and
         queued batches finish before a new connection tries to dispatch. *)
      let wait_for_dispatch = Option.map fst !dispatch_drain in
      Eio.Fiber.fork_daemon ~sw (fun () ->
        (* Add ±25% jitter to the backoff delay. The state machine's
           backoff_ms remains deterministic for testability; jitter
           belongs in the I/O layer. Prevents thundering
           herd when multiple instances restart simultaneously. *)
        let jitter_factor =
          let raw = Crypto_rng.generate 1 in
          let byte = Char.code raw.[0] in
          0.75 +. 0.5 *. (float_of_int byte /. 255.0)
        in
        let jittered_ms =
          int_of_float (float_of_int delay_ms *. jitter_factor)
        in
        Eio.Time.sleep clock (float_of_int jittered_ms /. 1000.0);
        Option.iter Eio.Promise.await wait_for_dispatch;
        submit_local Discord_gateway_state.Backoff_elapsed;
        `Stop_daemon)
    | Respond_to_interaction interaction ->
      Eio.Fiber.fork ~sw (fun () ->
        (* Never log the request, URL, payload or exception text. *)
        try on_interaction interaction with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | _ -> Log.Discord.warn "Discord interaction processing failed")
    | Emit_event _ | Emit_ambient _ -> ()
    | Log { level; message } -> log_effect level message
  in

  let deliver = function
    | Triggered ev ->
      let event, route =
        match ev with
        | Ready _ -> Discord_observability.Ready, Discord_observability.Control
        | Message_create _ ->
          Discord_observability.Message_create, Discord_observability.Triggered
        | Reaction_add _ ->
          Discord_observability.Reaction_add, Discord_observability.Triggered
        | Thread_tracked _ | Threads_bulk_tracked _ | Thread_removed _ ->
          Discord_observability.Ignored, Discord_observability.Control
        | Ignored _ -> Discord_observability.Ignored, Discord_observability.Control
      in
      Discord_observability.record_gateway_event ~route event;
      on_event ev
    | Ambient ev ->
      let event =
        match ev with
        | Ready _ -> Discord_observability.Ready
        | Message_create _ -> Discord_observability.Message_create
        | Reaction_add _ -> Discord_observability.Reaction_add
        | Thread_tracked _ | Threads_bulk_tracked _ | Thread_removed _ -> Discord_observability.Ignored
        | Ignored _ -> Discord_observability.Ignored
      in
      Discord_observability.record_gateway_event
        ~route:Discord_observability.Ambient event;
      on_ambient ev
  in
  let rec dispatch_loop () =
    match Eio.Stream.take dispatches with
    | Dispatch_stop ->
      let draining = !dispatch_drain in
      dispatch_drain := None;
      Option.iter (fun (_, release) -> Eio.Promise.resolve release ()) draining
    | Dispatch_batch batch ->
      List.iter deliver batch;
      if Eio.Stream.is_empty dispatches then (
        let draining = !dispatch_drain in
        dispatch_drain := None;
        Option.iter (fun (_, release) -> Eio.Promise.resolve release ()) draining);
      dispatch_loop ()
  in

  let publish (s', effects) =
    let previous = Discord_gateway_state.state !state in
    state := s';
    let next = Discord_gateway_state.state s' in
    (match next with
     | Discord_gateway_state.Awaiting_hello -> ()
     | Failed _ ->
       cancel_hello_timer ();
       heartbeat_ms := None
     | Disconnected | Identifying | Resuming | Connected _ | Reconnect_pending _ ->
       cancel_hello_timer ());
    let published = Atomic.exchange published_connection_state next in
    if not (Discord_gateway_state.same_phase published next) then on_phase_change ();
    (match previous, next with
     | Resuming, Connected _ ->
       Discord_observability.record_gateway_reconnect_outcome
         ~method_:Resume ~outcome:Reconnect_succeeded
     | Identifying, Connected _ ->
       if !has_connected_before then
         Discord_observability.record_gateway_reconnect_outcome
           ~method_:Fresh_identify ~outcome:Reconnect_succeeded;
       has_connected_before := true
     | (Disconnected | Awaiting_hello | Connected _ | Reconnect_pending _ | Failed _),
       Connected _
     | _, (Disconnected | Awaiting_hello | Identifying | Resuming
         | Reconnect_pending _ | Failed _) -> ());
    List.iter run_effect effects
  in
  let step_now (input : Discord_gateway_state.input) =
    let now = now_mono env in
    let input : Discord_gateway_state.input =
      match input with
      | Heartbeat_tick ->
        (match Discord_gateway_state.state !state with
         | (Connected _ | Identifying | Resuming)
           when Option.is_some !conn_ref && not (Atomic.get heartbeat_ack_ok) ->
           Discord_observability.record_gateway_ack_timeout ();
           Heartbeat_ack_timeout
         | Connected _ | Identifying | Resuming | Disconnected | Awaiting_hello
         | Reconnect_pending _ | Failed _ -> input)
      | Connect_requested | Frame_received _ | Frame_parse_error _ | Wss_closed _
      | Connect_failed _ | Heartbeat_ack_timeout | Hello_timeout
      | Backoff_elapsed | Status_change _ -> input
    in
    (* The policy is read on every step, not captured at connect: an operator
       who changes it mid-connection must not have to reconnect for the next
       message to be judged by it. Applying it here — the one step site —
       keeps [Discord_gateway_state] pure. *)
    let stepped = step_with_current_policy !state ~trigger_policy ~now_mono:now input in
    match List.filter_map delivery_of_effect (snd stepped) with
    | [] -> publish stepped
    | batch when Eio.Stream.length dispatches < dispatch_capacity ->
      (* This drive is the sole producer. Between the capacity check and
         [add], the worker can only free space. Each frame's batch is atomic. *)
      if Option.is_none !dispatch_drain then dispatch_drain := Some (Eio.Promise.create ());
      Eio.Stream.add dispatches (Dispatch_batch batch);
      publish stepped
    | _ :: _ ->
      (* Keep the previous sequence and state. A resumable session can send
         this frame again, while the admitted callbacks drain in order. *)
      let reason = "Discord dispatch queue saturated" in
      let closed : Discord_gateway_state.input = Wss_closed { code = 4000; reason } in
      let reconnect = Discord_gateway_state.step !state ~now_mono:now closed in
      publish reconnect
  in

  step_now Discord_gateway_state.Connect_requested;

  let is_failed () =
    match Discord_gateway_state.state !state with
    | Discord_gateway_state.Failed _ -> true
    | Disconnected | Awaiting_hello | Identifying | Resuming
    | Connected _ | Reconnect_pending _ -> false
  in
  let rec drive () =
    if is_failed () then (
      heartbeat_ms := None;
      cancel_hello_timer ();
      Eio.Stream.add dispatches Dispatch_stop)
    else begin
      (match Eio.Stream.take input_mailbox with
       | Local input -> step_now input
       | Attempt (gen, input) when Atomic.get connect_gen = gen -> step_now input
       | Attempt _ -> ()
       | Socket (conn, input) when connection_is_current conn -> step_now input
       | Socket _ -> ());
      drive ()
    end
  in
  Eio.Fiber.both dispatch_loop drive

let run ~sw ~env ~token ~intents ~trigger_policy ~on_event ~on_interaction ~on_ambient ~on_phase_change () =
  let transport =
    { connect =
        (fun ~sw ~url ->
          Discord_wss_connection.connect ~liveness:Discord_wss_connection.Protocol_heartbeat
            ~sw ~env ~url)
    ; read = Discord_wss_connection.read
    ; send_text = Discord_wss_connection.send_text
    ; close = Discord_wss_connection.close
    ; spawn = Discord_wss_connection.spawn
    }
  in
  run_with_transport ~transport ~dispatch_capacity:mailbox_capacity ~sw ~env ~token
    ~intents ~trigger_policy ~on_event ~on_interaction ~on_ambient ~on_phase_change ()

module For_testing = struct
  type nonrec 'conn transport = 'conn transport =
    { connect : sw:Eio.Switch.t -> url:string -> 'conn
    ; read : 'conn -> Discord_wss_connection.inbound
    ; send_text : 'conn -> string -> unit
    ; close : 'conn -> unit
    ; spawn : 'conn -> (unit -> unit) -> unit
    }

  let run_with_transport = run_with_transport
  let reader_should_continue_after_input = reader_should_continue_after_input
  let step_with_current_policy = step_with_current_policy
end

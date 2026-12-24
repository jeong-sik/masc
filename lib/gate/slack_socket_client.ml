(* Slack_socket_client — I/O layer that drives {!Slack_gateway_state}.

   Mirrors {!Discord_gateway_client}: open a WSS connection (URL fetched
   via apps.connections.open), fork a reader, parse envelopes, feed them
   to {!Slack_gateway_state.step}, and run the returned effects. All
   correctness lives in the pure state machine; this module only
   translates between bytes and typed inputs/effects.

   Reuses {!Discord_wss_connection}: the ws-direct+TLS transport is
   protocol-neutral, and Slack Socket Mode WSS URLs are the same
   [wss://host/path?query] shape as a Discord gateway URL, so we open the
   connection with the Slack-issued URL. No separate transport module is
   needed.

   Differences from the Discord gateway client:
   - No heartbeat opcode / no resume / no presence: Slack Socket Mode has no
     application heartbeat and never resumes a session — reconnect is always
     a fresh [apps.connections.open]. Liveness is the WebSocket's own: the
     connection pings every [ping_every_s] and a ping interval with no frame
     from Slack fails [read], which reaches the state machine as [Wss_closed]
     ({!Discord_wss_connection.liveness}). Without it a connection left on an
     address the host no longer has stays [Connected] and hears nothing.
   - [apps.connections.open]: the WSS URL is not constant. The FSM emits
     [Apps_connections_open]; this layer fetches the URL via
     {!Slack_rest_client.send} and feeds
     [Apps_connections_open_succeeded] back into the drive loop.
   - Event ACK follows the host's durable ingress receipt. The original
     envelope ID stays with the event; refusal or exception leaves it unacked
     and a retry reaches the same durable host owner. Control ACK is direct.
   - WSS connect failure maps to [Wss_closed]: the Slack FSM has no
     separate [Connect_failed] input — [Awaiting_hello, Wss_closed] routes
     to [Reconnect_pending] with the same backoff path, so a connect-time
     failure is indistinguishable from an early peer close, which is fine:
     both retry the same way.

   See: lib/gate/discord_gateway_state.mli, the Discord state machine
   this module is modeled on. *)

(* Re-export the caller-facing types so callers don't reach into the state
   machine module directly. Matches the {!mli}. *)
type slack_event = Slack_gateway_state.slack_event
type trigger_policy = Slack_gateway_state.trigger_policy

(* now_mono as float seconds. The state machine treats it as opaque; we only
   need it monotone-increasing. Identical to Discord_gateway_client. *)
let now_mono env =
  let m = Eio.Time.Mono.now (Eio.Stdenv.mono_clock env) in
  Int64.to_float (Mtime.to_uint64_ns m) /. 1e9

let log_effect level message =
  match level with
  | `Info -> Log.Slack.info "%s" message
  | `Warn -> Log.Slack.warn "%s" message
  | `Error -> Log.Slack.error "%s" message

(* Translate a ws-direct [inbound] event into a state-machine [input]. Slack
   envelopes are JSON text; the peer Close surfaces as [Wss_closed]. The
   FSM owns parsing ([parse_envelope]); this just routes Ok/Error into
   [Envelope_received] / [Envelope_parse_error]. *)
let envelope_to_input ~bot_user_id (inbound : Discord_wss_connection.inbound) =
  match inbound with
  | Discord_wss_connection.Message content -> (
      match Yojson.Safe.from_string content with
      | exception Yojson.Json_error msg ->
        Some (Slack_gateway_state.Envelope_parse_error ("json: " ^ msg))
      | json -> (
        match Slack_gateway_state.parse_envelope ~bot_user_id json with
        | Ok env -> Some (Slack_gateway_state.Envelope_received env)
        | Error msg -> Some (Slack_gateway_state.Envelope_parse_error msg)))
  | Discord_wss_connection.Closed { code; reason } ->
    let reason =
      Printf.sprintf "wss closed: code=%d%s" code
        (if String.equal reason "" then "" else " " ^ reason)
    in
    Some (Slack_gateway_state.Wss_closed { reason })

(* The reader stops only on [Wss_closed]: there is no socket to keep alive
   once the transport reports Close. Every other input is read off the same
   connection and the loop continues. *)
let reader_should_continue_after_input = function
  | Slack_gateway_state.Wss_closed _ -> false
  | Slack_gateway_state.Connect_requested
  | Slack_gateway_state.Apps_connections_open_succeeded _
  | Slack_gateway_state.Apps_connections_open_failed _
  | Slack_gateway_state.Envelope_received _
  | Slack_gateway_state.Envelope_parse_error _
  | Slack_gateway_state.Hello_timeout
  | Slack_gateway_state.Backoff_elapsed
  | Slack_gateway_state.Identity_rejected _ -> true

(* RFC a-keeper-has-its-own-slack-app §3.3: what this returns decides whether
   a Keeper's own app closes for good. *)
(* RFC 6455 section 3. Keep the ticket and query byte-for-byte intact. *)
let valid_opening url =
  match Uri.of_string url with
  | uri ->
    Option.equal String.equal (Uri.scheme uri) (Some "wss")
    && Option.exists (fun host -> not (String.equal host "")) (Uri.host uri)
    && Option.is_none (Uri.userinfo uri) && Option.is_none (Uri.fragment uri)
    && not (String.exists (fun ch -> Char.code ch <= 32 || Char.code ch = 127) url)
  | exception (Invalid_argument _ | Failure _) -> false

let wss_url_of_response ~status ~body : (string, Slack_app.slack_call_error) result =
  if status <> 200 then
    Error (Slack_app.call_error_of_rest (Slack_rest_client.Http_status { code = status; body }))
  else
    match Slack_rest_client.parse_web_response ~status ~body with
    | Error error -> Error (Slack_app.call_error_of_rest error)
    | Ok json ->
      (match Gate_rest_json.string_field "url" json with
       | Some url when valid_opening url -> Ok url
       | Some _ | None -> Error (Slack_app.Malformed_response "missing or invalid socket URL"))

(* apps.connections.open → fresh WSS URL. POST with the app-level token
   ([xapp-...]). Returns [Ok url] on Slack [{ok:true,url:"..."}]. A failure is
   the typed error the state machine's retry rule reads (RFC
   a-keeper-has-its-own-slack-app §3.3). The app token leaves the process
   only in this one Authorization header. *)
let fetch_wss_url ?clock ?(timeout_sec = Slack_rest_client.default_http_timeout_sec)
    ~app_token () : (string, Slack_app.slack_call_error) result =
  let headers =
    ("Content-Type", "application/x-www-form-urlencoded; charset=utf-8")
    :: Slack_rest_client.auth_headers ~token:app_token
  in
  (* The state machine's backoff is this call's retry, so a rate limit is
     the answer. *)
  match
    Slack_rest_client.send ?clock ~wait:Slack_rest_client.Return_at_once ~timeout_sec
      (Slack_web_method.(url Apps_connections_open), headers, "")
  with
  | Error error -> Error (Slack_app.call_error_of_rest error)
  | Ok (response : Masc_http_client.response) ->
    wss_url_of_response ~status:response.status ~body:response.body

type identity = { keeper_name : string; bot : Slack_app.bot_identity }

(* RFC a-keeper-has-its-own-slack-app §3.3 step 6: what the state machine
   steps on next. Another app's [hello] may have closed this one: asked before
   each input, it replaces that input, so queued envelopes are not delivered
   or ACKed. This app's own [hello] is compared with the app table where the
   state machine takes it, in [Awaiting_hello]. A closed app takes its inputs
   as they are. *)
let input_to_step ~closed_by_other ~claim_hello state (input : Slack_gateway_state.input) =
  let module S = Slack_gateway_state in
  let unless_closed_by_other next =
    match closed_by_other () with
    | Some rejection -> S.Identity_rejected rejection
    | None -> next ()
  in
  match S.state state with
  | S.Disconnected | S.Failed _ -> input
  | S.Connected | S.Reconnect_pending _ -> unless_closed_by_other (fun () -> input)
  | S.Awaiting_hello ->
    unless_closed_by_other (fun () ->
      match input with
      | S.Envelope_received { kind = S.Hello_env { app_id }; _ } -> (
        match claim_hello ~app_id with
        | Ok () -> input
        | Error rejection -> S.Identity_rejected rejection)
      | S.Envelope_received
          { kind = S.Events_api_env | S.Disconnect_env _ | S.Reconnect_env | S.Interactive_env | S.Ignored_env _; _ }
      | S.Connect_requested | S.Apps_connections_open_succeeded _ | S.Apps_connections_open_failed _
      | S.Envelope_parse_error _ | S.Wss_closed _ | S.Hello_timeout | S.Backoff_elapsed
      | S.Identity_rejected _ ->
        input)

(* Ack an envelope. Built with Yojson so an envelope id containing
   JSON-special characters (none in practice — they are UUIDs) cannot break
   the frame. *)
let ack_payload envelope_id =
  Yojson.Safe.to_string (`Assoc [ ("envelope_id", `String envelope_id) ])

(* Named so a test can hold the one thing the step loop must not forget: the
   policy is re-read here, not at connect. Inlining this back into [step_now]
   would leave the injection unguarded — a stale policy decides quietly and
   looks exactly like a correct one. *)
let step_with_current_policy state ~trigger_policy ~now_mono input =
  Slack_gateway_state.step
    (Slack_gateway_state.with_trigger_policy state (trigger_policy ()))
    ~now_mono
    input
;;

let deliver ~admit ~send_ack (delivery : Slack_gateway_state.delivery) =
  let accepted =
    match admit delivery.event with
    | result -> result
    | exception (Eio.Cancel.Cancelled _ as error) -> raise error
    | exception error ->
      Error (Slack_gateway_state.Retryable_refusal (Printexc.to_string error))
  in
  match accepted with
  | Error _ as error -> error
  | Ok receipt ->
    Option.iter send_ack delivery.envelope_id;
    Ok receipt
;;

(* Bound the mailbox and the concurrent callbacks of one socket separately
   at the same capacity. Taking the slot before forking keeps a burst of
   slow Slack reads from creating an unbounded queue of waiting fibers. *)
let mailbox_capacity = 64

let hand_over ~sw ~slots ~admit ~send_ack ~refused (delivery : Slack_gateway_state.delivery) =
  let take () =
    match deliver ~admit ~send_ack delivery with
    | Ok (Slack_gateway_state.Durable_accepted | Slack_gateway_state.Intentionally_ignored _) -> ()
    | Error (Slack_gateway_state.Retryable_refusal detail) -> refused detail
  in
  match delivery.event with
  | Slack_gateway_state.Reaction_added _ | Slack_gateway_state.Agent_session_stopped _
  | Slack_gateway_state.Question_submitted _ ->
    (* The first two read from Slack and still owe their ACK. A question
       arrives acknowledged and may write the answer log. All three stay
       on the app's switch so shutdown waits for the callbacks. *)
    Eio.Semaphore.acquire slots;
    Eio.Fiber.fork ~sw (fun () ->
      Fun.protect ~finally:(fun () -> Eio.Semaphore.release slots) @@ fun () ->
      (* [deliver] answers for the host's exceptions, so what is caught here
         is a failed ACK. Left to rise, it would fail the gateway's switch. *)
      try take () with
      | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
      | exn -> refused (Printexc.to_string exn))
  | Slack_gateway_state.Message_create _ | Slack_gateway_state.App_mention _
  | Slack_gateway_state.Feedback_given _
  | Slack_gateway_state.Tool_approval_action _ | Slack_gateway_state.App_home_opened _
  | Slack_gateway_state.App_context_changed _ | Slack_gateway_state.Agent_session_title_changed _
  | Slack_gateway_state.Ignored_event _ -> take ()
;;

type opening = string option Atomic.t

let opening url = Atomic.make (Some url)

let next_url initial ~fetch =
  match Option.bind initial (fun one -> Atomic.exchange one None) with
  | Some url -> Ok url
  | None -> fetch ()

type 'conn transport =
  { connect : sw:Eio.Switch.t -> url:string -> 'conn
  ; read : 'conn -> Discord_wss_connection.inbound
  ; send_text : 'conn -> string -> unit
  ; close : 'conn -> unit
  ; spawn : 'conn -> (unit -> unit) -> unit
  }

type 'conn drive_input =
  | Local of Slack_gateway_state.input
  | Attempt of int * Slack_gateway_state.input
  | Socket of 'conn * Slack_gateway_state.input

let run_with_transport
      ?initial
      ?(hello_timeout_s = Slack_gateway_state.awaiting_hello_timeout_seconds)
      ~transport ~fetch_url ~claim_hello ~closed_by_other ~on_connection_state
      ~sw ~env ~bot_user_id ~reconnect_waits ~trigger_policy ~on_event
      ~on_ambient ~on_thread_message () =
  Eio.Switch.check sw;
  Eio.Switch.run @@ fun run_sw ->
  let config : Slack_gateway_state.config =
    { trigger_policy = trigger_policy (); bot_user_id; reconnect_waits }
  in
  let state = ref (Slack_gateway_state.create ~config) in
  let conn_ref : 'conn option ref = ref None in
  let connect_gen = Atomic.make 0 in
  let input_mailbox = Eio.Stream.create mailbox_capacity in
  let slots = Eio.Semaphore.make mailbox_capacity in
  let clock = Eio.Stdenv.clock env in
  let cancel_hello_wait : (unit -> unit) ref = ref ignore in
  let cancel_hello_timer () =
    let cancel = !cancel_hello_wait in
    cancel_hello_wait := ignore;
    cancel ()
  in

  let connection_is_current conn =
    match !conn_ref with Some current -> current == conn | None -> false
  in

  let enqueue_if_current conn input =
    if connection_is_current conn then begin
      Eio.Stream.add input_mailbox (Socket (conn, input));
      true
    end else begin
      Log.Slack.debug
        "dropping slack gateway input from inactive WSS connection";
      false
    end
  in

  let reader_loop conn =
    let rec loop () =
      if not (connection_is_current conn) then
        Log.Slack.debug "stopping inactive slack gateway reader"
      else
        (* Cancellation is how this reader is stopped, not a failure to
           report. [Discord_wss_connection.close] cancels the per-connection
           [session_sw] this fiber runs on, which is what makes the blocking
           [read] raise here. By then the closer has already driven the state
           machine through [Close_wss] and cleared [conn_ref], so
           [enqueue_if_current] would drop anything added from here anyway.
           The other exits enqueue [Wss_closed] because nothing else knows
           the connection ended; this one has a closer that does. The only
           other way to reach it is the app switch going down, where the
           state machine is being torn down as well. *)
        (match transport.read conn with
         | exception Eio.Cancel.Cancelled _ -> ()
         | exception End_of_file ->
           let (_ : bool) =
             enqueue_if_current conn
               (Slack_gateway_state.Wss_closed { reason = "eof" })
           in
           ()
         | exception e ->
           let (_ : bool) =
             enqueue_if_current conn
               (Slack_gateway_state.Wss_closed
                  { reason = Printexc.exn_slot_name e })
           in
           ()
         | inbound ->
           (match envelope_to_input ~bot_user_id inbound with
            | Some inp ->
              if
                enqueue_if_current conn inp
                && reader_should_continue_after_input inp
              then loop ()
            | None -> loop ()))
    in
    loop ()
  in

  let deliver_to_host admit delivery =
    (* A callback may outlive the connection that received the event. *)
    let received_on = !conn_ref in
    let send_ack envelope_id =
      match received_on with
      | Some conn when connection_is_current conn ->
        transport.send_text conn (ack_payload envelope_id)
      | Some _ | None ->
        log_effect `Warn "host accepted Slack event; connection absent before ACK"
    in
    hand_over ~sw:run_sw ~slots ~admit ~send_ack
      ~refused:(fun detail -> log_effect `Warn ("Slack event left without its ACK: " ^ detail))
      delivery
  in

  let run_effect (eff : Slack_gateway_state.gateway_effect) =
    match eff with
    | Slack_gateway_state.Apps_connections_open ->
      (* Fetch off the drive loop: apps.connections.open is a network call
         (hundreds of ms), so run it in its own fiber and feed the result
         back as an input. Keeps the drive loop responsive for acks. *)
      Eio.Fiber.fork_daemon ~sw:run_sw (fun () ->
          (match next_url initial ~fetch:fetch_url with
           | Ok url ->
             Eio.Stream.add input_mailbox
               (Local (Slack_gateway_state.Apps_connections_open_succeeded { url }))
           | Error error ->
             Eio.Stream.add input_mailbox
               (Local (Slack_gateway_state.Apps_connections_open_failed { error })));
          `Stop_daemon)
    | Slack_gateway_state.Open_wss { url } ->
      let gen = Atomic.fetch_and_add connect_gen 1 + 1 in
      cancel_hello_timer ();
      (match !conn_ref with
       | Some old_conn ->
         log_effect `Warn
           "Open_wss while conn_ref still Some; force-closing stale connection";
         conn_ref := None;
         transport.close old_conn
       | None -> ());
      (* Arm an explicit Awaiting_hello deadline independent of WebSocket
         Ping/Pong liveness so a peer that answers Pings without sending a
         valid hello envelope cannot wedge this app forever. *)
      let hello_done, resolve_hello_done = Eio.Promise.create () in
      cancel_hello_wait := (fun () -> Eio.Promise.resolve resolve_hello_done ());
      Eio.Fiber.fork_daemon ~sw:run_sw (fun () ->
        Eio.Fiber.first
          (fun () -> Eio.Promise.await hello_done)
          (fun () ->
             Eio.Time.sleep clock hello_timeout_s;
             if Atomic.get connect_gen = gen then
               Eio.Stream.add input_mailbox
                 (Attempt (gen, Slack_gateway_state.Hello_timeout)));
        `Stop_daemon);
      (* Connect off the drive loop so slow DNS/TLS handshakes never stall
         drive () and Wss_closed enqueueing cannot self-deadlock on a full
         bounded input_mailbox. *)
      Eio.Fiber.fork_daemon ~sw:run_sw (fun () ->
        (match transport.connect ~sw:run_sw ~url with
         | conn ->
           if Atomic.get connect_gen = gen then begin
             conn_ref := Some conn;
             transport.spawn conn (fun () -> reader_loop conn)
           end else
             transport.close conn
         | exception (Eio.Cancel.Cancelled _ as e) -> raise e
         | exception exn ->
           if Atomic.get connect_gen = gen then begin
             let reason = Printexc.exn_slot_name exn in
             log_effect `Warn
               (Printf.sprintf "slack wss connect failed: %s" reason);
             Eio.Stream.add input_mailbox
               (Attempt
                  ( gen
                  , Slack_gateway_state.Wss_closed
                      { reason = "wss connect failed: " ^ reason } ))
           end);
        `Stop_daemon)
    | Slack_gateway_state.Close_wss ->
      ignore (Atomic.fetch_and_add connect_gen 1);
      cancel_hello_timer ();
      let closing = !conn_ref in
      conn_ref := None;
      Option.iter transport.close closing
    | Slack_gateway_state.Send_ack { envelope_id } -> (
      match !conn_ref with
      | None ->
        log_effect `Warn "Send_ack while conn_ref is None; dropping"
      | Some conn ->
        transport.send_text conn (ack_payload envelope_id))
    | Slack_gateway_state.Emit_event delivery -> deliver_to_host on_event delivery
    | Slack_gateway_state.Emit_ambient delivery -> deliver_to_host on_ambient delivery
    | Slack_gateway_state.Emit_thread_message delivery ->
      deliver_to_host on_thread_message delivery
    | Slack_gateway_state.Schedule_backoff { delay_sec } ->
      Eio.Fiber.fork_daemon ~sw:run_sw (fun () ->
          (* ±25% jitter, same shape as Discord_gateway_client. The FSM's
             delay_sec stays deterministic for testability; jitter belongs
             in the I/O layer to prevent thundering herd. *)
          let jitter_factor =
            let raw = Crypto_rng.generate 1 in
            let byte = Char.code raw.[0] in
            0.75 +. (0.5 *. (float_of_int byte /. 255.0))
          in
          Eio.Time.sleep clock (delay_sec *. jitter_factor);
          Eio.Stream.add input_mailbox (Local Slack_gateway_state.Backoff_elapsed);
          `Stop_daemon)
    | Slack_gateway_state.Log { level; message } -> log_effect level message
  in

  let step_now input =
    let now = now_mono env in
    let (s', effects) =
      step_with_current_policy !state ~trigger_policy ~now_mono:now input
    in
    state := s';
    let next = Slack_gateway_state.state s' in
    (match next with
     | Slack_gateway_state.Awaiting_hello -> ()
     | Disconnected | Connected | Reconnect_pending _ | Failed _ ->
       cancel_hello_timer ());
    on_connection_state next;
    List.iter run_effect effects
  in

  step_now Slack_gateway_state.Connect_requested;

  let is_failed () =
    match Slack_gateway_state.state !state with
    | Slack_gateway_state.Failed _ -> true
    | Disconnected | Awaiting_hello | Connected | Reconnect_pending _ -> false
  in
  let to_step input = input_to_step ~closed_by_other ~claim_hello !state input in
  let rec drive () =
    if is_failed () then cancel_hello_timer ()
    else begin
      (match Eio.Stream.take input_mailbox with
       | Local input -> step_now (to_step input)
       | Attempt (gen, input) when Atomic.get connect_gen = gen ->
         step_now (to_step input)
       | Attempt _ -> ()
       | Socket (conn, input) when connection_is_current conn ->
         step_now (to_step input)
       | Socket _ -> ());
      drive ()
    end
  in
  drive ()

let run ?initial ~sw ~env ~identity ~app_token ~ping_every_s ~reconnect_waits ~trigger_policy ~on_event
    ~on_ambient
    ~on_thread_message () =
  let { keeper_name; bot } = identity in
  let bot_user_id = Some bot.Slack_app.bot_user_id in
  let claim_hello ~app_id = Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id in
  let closed_by_other () = Slack_apps.closed_by_other ~keeper_name in
  if String.equal app_token "" then
    (* No-op: a server without Slack configured must be unaffected. *)
    Log.Slack.info "slack socket mode disabled (empty app token)"
  else
    let clock = Eio.Stdenv.clock env in
    let transport =
      { connect =
          (fun ~sw ~url ->
            Discord_wss_connection.connect
              ~liveness:(Discord_wss_connection.Ping_every ping_every_s) ~sw ~env ~url)
      ; read = Discord_wss_connection.read
      ; send_text = Discord_wss_connection.send_text
      ; close = Discord_wss_connection.close
      ; spawn = Discord_wss_connection.spawn
      }
    in
    run_with_transport ?initial ~transport
      ~fetch_url:(fetch_wss_url ~clock ~app_token)
      ~claim_hello ~closed_by_other
      ~on_connection_state:(Slack_apps.set_connection ~keeper_name)
      ~sw ~env ~bot_user_id ~reconnect_waits ~trigger_policy ~on_event ~on_ambient
      ~on_thread_message ()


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
  let next_url = next_url
  let deliver = deliver
  let hand_over = hand_over
  let step_with_current_policy = step_with_current_policy
  let wss_url_of_response = wss_url_of_response
  let input_to_step = input_to_step
end

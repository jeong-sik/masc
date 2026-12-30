(* Slack_socket_client — I/O layer that drives {!Slack_gateway_state}.

   Mirrors {!Discord_gateway_client}: open a WSS connection (URL fetched
   via apps.connections.open), fork a reader, parse envelopes, feed them
   to {!Slack_gateway_state.step}, and run the returned effects. All
   correctness lives in the pure state machine; this module only
   translates between bytes and typed inputs/effects.

   {!Gateway_socket} holds the connection for both: Slack Socket Mode WSS URLs
   are the same [wss://host/path?query] shape as a Discord gateway URL.

   Differences from the Discord gateway client:
   - No heartbeat opcode / no resume / no presence: Slack Socket Mode has no
     application heartbeat and never resumes a session — reconnect is always
     a fresh [apps.connections.open]. Liveness is the WebSocket's own: the
     connection pings every [ping_every_s] and a ping interval with no frame
     from Slack fails [read], which reaches the state machine as [Wss_closed]
     ({!Wss_connection.liveness}). Without it a connection left on an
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

let log_effect level message =
  match level with
  | `Info -> Log.Slack.info "%s" message
  | `Warn -> Log.Slack.warn "%s" message
  | `Error -> Log.Slack.error "%s" message

let input_of_message ~bot_user_id text : Slack_gateway_state.input =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error message -> Envelope_parse_error ("json: " ^ message)
  | json ->
    (match Slack_gateway_state.parse_envelope ~bot_user_id json with
     | Ok envelope -> Envelope_received envelope
     | Error message -> Envelope_parse_error message)

(* The socket URL carries a ticket, and the message of an exception can quote the
   URL. Only the exception's name is told. *)
let reading ~bot_user_id : Slack_gateway_state.input Gateway_socket.reading =
  let wss_closed reason = Slack_gateway_state.Wss_closed { reason } in
  { Gateway_socket.message = input_of_message ~bot_user_id
  ; closed =
      (fun ~code ~reason ->
        wss_closed
          (Printf.sprintf "wss closed: code=%d%s" code
             (if String.equal reason "" then "" else " " ^ reason)))
  ; broken =
      (function
       | End_of_file -> wss_closed "eof"
       | error -> wss_closed (Printexc.exn_slot_name error))
  ; refused =
      (fun error ->
        let reason = Printexc.exn_slot_name error in
        Log.Slack.warn "slack wss connect failed: %s" reason;
        wss_closed ("wss connect failed: " ^ reason))
  ; silent = Slack_gateway_state.Hello_timeout
  }

(* RFC a-keeper-has-its-own-slack-app §3.3: what this returns decides whether
   a Keeper's own app closes for good. *)
(* RFC 6455 section 3. Keep the ticket and query byte-for-byte intact. *)
let valid_opening url =
  match Url_text.read url with
  | Some uri ->
    Option.equal String.equal (Uri.scheme uri) (Some "wss")
    && Option.exists (fun host -> not (String.equal host "")) (Uri.host uri)
    && Option.is_none (Uri.userinfo uri) && Option.is_none (Uri.fragment uri)
    && not (String.exists (fun ch -> Char.code ch <= 32 || Char.code ch = 127) url)
  | None -> false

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
   policy is re-read here, not at connect. Inlining this back into [step]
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

(* Callbacks of one socket that may run at the same time. Taking the slot before
   forking keeps a burst of slow Slack reads from creating an unbounded queue of
   waiting fibers. *)
let callback_slots = 64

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

(* {1 One run} *)

type admit =
  Slack_gateway_state.slack_event ->
  (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result

type 'conn t =
  { sw : Eio.Switch.t
  ; socket : ('conn, Slack_gateway_state.input) Gateway_socket.t
  ; slots : Eio.Semaphore.t
  ; initial : opening option
  ; fetch_url : unit -> (string, Slack_app.slack_call_error) result
  ; claim_hello : app_id:string option -> (unit, Slack_app.identity_rejection) result
  ; closed_by_other : unit -> Slack_app.identity_rejection option
  ; on_connection_state : Slack_gateway_state.connection_state -> unit
  ; trigger_policy : unit -> trigger_policy
  ; on_invalid_bot_identity : Slack_gateway_state.message_coordinates option -> unit
  ; on_event : admit
  ; on_ambient : admit
  ; on_thread_message : admit
  ; mutable machine : Slack_gateway_state.t
  }

(* Off the drive loop: [apps.connections.open] takes hundreds of milliseconds, and
   the envelopes that arrive meanwhile still want their ACK. *)
let ask_for_url t =
  Eio.Fiber.fork_daemon ~sw:t.sw (fun () ->
    Gateway_socket.submit t.socket
      (match next_url t.initial ~fetch:t.fetch_url with
       | Ok url -> Slack_gateway_state.Apps_connections_open_succeeded { url }
       | Error error -> Slack_gateway_state.Apps_connections_open_failed { error });
    `Stop_daemon)

(* A callback may outlive the connection that received the event, and Slack takes
   an ACK only on that one. *)
let deliver_to_host t admit delivery =
  let reply = Gateway_socket.sender t.socket in
  hand_over ~sw:t.sw ~slots:t.slots ~admit
    ~send_ack:(fun envelope_id ->
      if not (reply (ack_payload envelope_id)) then
        Log.Slack.warn "host accepted Slack event; connection absent before ACK")
    ~refused:(Log.Slack.warn "Slack event left without its ACK: %s")
    delivery

let run_effect t (effect_ : Slack_gateway_state.gateway_effect) =
  match effect_ with
  | Apps_connections_open -> ask_for_url t
  | Open_wss { url } -> Gateway_socket.connect t.socket ~url
  | Close_wss -> Gateway_socket.close t.socket
  | Send_ack { envelope_id } ->
    if not (Gateway_socket.send t.socket (ack_payload envelope_id)) then
      Log.Slack.warn "Slack ACK dropped: no connection"
  | Report_invalid_bot_identity coordinates ->
    Slack_observability.record_gateway_event ~route:Control Slack_observability.Invalid_bot_identity;
    t.on_invalid_bot_identity coordinates
  | Emit_event delivery -> deliver_to_host t t.on_event delivery
  | Emit_ambient delivery -> deliver_to_host t t.on_ambient delivery
  | Emit_thread_message delivery -> deliver_to_host t t.on_thread_message delivery
  | Schedule_backoff { delay_sec } ->
    Gateway_socket.after_backoff t.socket ~seconds:delay_sec (fun () ->
      Slack_gateway_state.Backoff_elapsed)
  | Log { level; message } -> log_effect level message

let step t input =
  let machine, effects =
    step_with_current_policy t.machine ~trigger_policy:t.trigger_policy
      ~now_mono:(Gateway_socket.now t.socket) input
  in
  t.machine <- machine;
  let next = Slack_gateway_state.state machine in
  (match next with
   | Awaiting_hello -> ()
   | Disconnected | Connected | Reconnect_pending _ | Failed _ ->
     Gateway_socket.hello_heard t.socket);
  t.on_connection_state next;
  List.iter (run_effect t) effects

let rec drive t =
  match Slack_gateway_state.state t.machine with
  | Failed _ -> ()
  | Disconnected | Awaiting_hello | Connected | Reconnect_pending _ ->
    let input = Gateway_socket.next t.socket in
    step t
      (input_to_step ~closed_by_other:t.closed_by_other ~claim_hello:t.claim_hello
         t.machine input);
    drive t

let run_with_transport
      ?initial
      ?(hello_timeout_s = Slack_gateway_state.awaiting_hello_timeout_seconds)
      ~transport ~fetch_url ~claim_hello ~closed_by_other ~on_connection_state
      ~sw ~env ~bot_user_id ~reconnect_waits ~trigger_policy ~on_invalid_bot_identity ~on_event
      ~on_ambient ~on_thread_message () =
  Eio.Switch.check sw;
  Eio.Switch.run @@ fun sw ->
  let config : Slack_gateway_state.config =
    { trigger_policy = trigger_policy (); bot_user_id; reconnect_waits }
  in
  let t =
    { sw
    ; socket =
        Gateway_socket.create ~sw ~env ~hello_timeout_s transport (reading ~bot_user_id)
    ; slots = Eio.Semaphore.make callback_slots
    ; initial
    ; fetch_url
    ; claim_hello
    ; closed_by_other
    ; on_connection_state
    ; trigger_policy
    ; on_invalid_bot_identity
    ; on_event
    ; on_ambient
    ; on_thread_message
    ; machine = Slack_gateway_state.create ~config
    }
  in
  step t Slack_gateway_state.Connect_requested;
  drive t

let run ?initial ~sw ~env ~identity ~app_token ~ping_every_s ~reconnect_waits ~trigger_policy
    ~on_invalid_bot_identity ~on_event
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
    run_with_transport ?initial
      ~transport:
        (Gateway_socket.wss ~env ~liveness:(Wss_connection.Ping_every ping_every_s))
      ~fetch_url:(fetch_wss_url ~clock ~app_token)
      ~claim_hello ~closed_by_other
      ~on_connection_state:(Slack_apps.set_connection ~keeper_name)
      ~sw ~env ~bot_user_id ~reconnect_waits ~trigger_policy ~on_invalid_bot_identity ~on_event ~on_ambient
      ~on_thread_message ()


module For_testing = struct
  let run_with_transport = run_with_transport
  let next_url = next_url
  let deliver = deliver
  let hand_over = hand_over
  let wss_url_of_response = wss_url_of_response
  let input_to_step = input_to_step
end

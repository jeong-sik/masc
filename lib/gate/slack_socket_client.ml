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
  | Slack_gateway_state.Backoff_elapsed
  | Slack_gateway_state.Identity_rejected _ -> true

(* RFC a-keeper-has-its-own-slack-app §3.3: what this returns decides whether
   a Keeper's own app closes for good. *)
let wss_url_of_response ~status ~body : (string, Slack_app.slack_call_error) result =
  match status with
  | 200 -> (
      match Yojson.Safe.from_string body with
      | exception Yojson.Json_error msg -> Error (Slack_app.Malformed_response ("json: " ^ msg))
      | `Assoc fields -> (
        match List.assoc_opt "ok" fields with
        | Some (`Bool true) -> (
          match List.assoc_opt "url" fields with
          | Some (`String u) -> Ok u
          | _ -> Error (Slack_app.Malformed_response "ok=true without a url"))
        | Some (`Bool false) -> (
          match List.assoc_opt "error" fields with
          | Some (`String name) ->
            Error (Slack_app.Slack_api (Slack_app.slack_api_error_of_string name))
          | _ -> Error (Slack_app.Malformed_response "ok=false without an error name"))
        | _ -> Error (Slack_app.Malformed_response "no boolean ok"))
      | _ -> Error (Slack_app.Malformed_response "not a JSON object"))
  | code -> Error (Slack_app.call_error_of_rest (Slack_rest_client.Http_status { code; body }))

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

(* RFC a-keeper-has-its-own-slack-app §3.3: the shared app reconnects after
   every failure, as before; a Keeper's own app closes on one that does not
   pass. *)
let retry_rule_of_app : Slack_app.t -> Slack_gateway_state.retry_rule = function
  | Slack_app.Shared -> Slack_gateway_state.Always_retry
  | Slack_app.Keeper_app _ -> Slack_gateway_state.Close_on_rejection

type identity =
  | Shared_identity of { bot_user_id : string option }
  | Keeper_identity of { keeper_name : string; bot : Slack_app.bot_identity }

let app_of_identity = function
  | Shared_identity _ -> Slack_app.Shared
  | Keeper_identity { keeper_name; _ } -> Slack_app.Keeper_app { keeper_name }

let bot_user_id_of_identity = function
  | Shared_identity { bot_user_id } -> bot_user_id
  | Keeper_identity { bot; _ } -> Some bot.Slack_app.bot_user_id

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
      | S.Envelope_parse_error _ | S.Wss_closed _ | S.Backoff_elapsed | S.Identity_rejected _ ->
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

(* A reaction is taken only after Slack has told who put it on and on what,
   so it gets its own fiber and the inputs behind it do not wait. Its ACK
   still follows the host's acceptance. Every other event is taken in the
   order it came. *)
let hand_over ~sw ~admit ~send_ack ~refused (delivery : Slack_gateway_state.delivery) =
  let take () =
    match deliver ~admit ~send_ack delivery with
    | Ok (Slack_gateway_state.Durable_accepted | Slack_gateway_state.Intentionally_ignored _) -> ()
    | Error (Slack_gateway_state.Retryable_refusal detail) -> refused detail
  in
  match delivery.event with
  | Slack_gateway_state.Reaction_added _ ->
    Eio.Fiber.fork ~sw (fun () ->
      (* [deliver] answers for the host's exceptions, so what is caught here
         is a failed ACK. Left to rise, it would fail the gateway's switch. *)
      try take () with
      | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
      | exn -> refused (Printexc.to_string exn))
  | Slack_gateway_state.Message_create _ | Slack_gateway_state.App_mention _
  | Slack_gateway_state.Agent_session_stopped _ | Slack_gateway_state.Feedback_given _
  | Slack_gateway_state.Tool_approval_action _ | Slack_gateway_state.App_home_opened _
  | Slack_gateway_state.App_context_changed _ | Slack_gateway_state.Agent_session_title_changed _
  | Slack_gateway_state.Ignored_event _ -> take ()
;;

let run ~sw ~env ~identity ~app_token ~ping_every_s ~trigger_policy ~on_event ~on_ambient
    ~on_thread_message () =
  let app = app_of_identity identity in
  let bot_user_id = bot_user_id_of_identity identity in
  let claim_hello ~app_id =
    match identity with
    | Shared_identity _ ->
      Slack_apps.claim_shared_hello ~app_id;
      Ok ()
    | Keeper_identity { keeper_name; bot } -> Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id
  in
  let closed_by_other () = Slack_apps.closed_by_other app in
  if String.equal app_token "" then
    (* No-op: a server without Slack configured must be unaffected. *)
    Log.Slack.info "slack socket mode disabled (empty app token)"
  else
    let config : Slack_gateway_state.config =
      { trigger_policy = trigger_policy (); bot_user_id; retry_rule = retry_rule_of_app app }
    in
    let state = ref (Slack_gateway_state.create ~config) in
    let conn_ref : Discord_wss_connection.conn option ref = ref None in
    let connect_gen = Atomic.make 0 in
    let input_mailbox = Eio.Stream.create 64 in
    let clock = Eio.Stdenv.clock env in

    let connection_is_current conn =
      match !conn_ref with Some current -> current == conn | None -> false
    in

    let enqueue_if_current conn input =
      if connection_is_current conn then begin
        Eio.Stream.add input_mailbox input;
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
          (match Discord_wss_connection.read conn with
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
                    { reason = Printexc.to_string e })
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
      (* The connection may be replaced while a reaction is read. *)
      let received_on = !conn_ref in
      let send_ack envelope_id =
        match received_on with
        | Some conn when connection_is_current conn ->
          Discord_wss_connection.send_text conn (ack_payload envelope_id)
        | Some _ | None ->
          log_effect `Warn "host accepted Slack event; connection absent before ACK"
      in
      hand_over ~sw ~admit ~send_ack
        ~refused:(fun detail -> log_effect `Warn ("Slack event left without its ACK: " ^ detail))
        delivery
    in

    let run_effect (eff : Slack_gateway_state.gateway_effect) =
      match eff with
      | Slack_gateway_state.Apps_connections_open ->
        (* Fetch off the drive loop: apps.connections.open is a network call
           (hundreds of ms), so run it in its own fiber and feed the result
           back as an input. Keeps the drive loop responsive for acks. *)
        Eio.Fiber.fork ~sw (fun () ->
            match fetch_wss_url ~clock ~app_token () with
            | Ok url ->
              Eio.Stream.add input_mailbox
                (Slack_gateway_state.Apps_connections_open_succeeded { url })
            | Error error ->
              Eio.Stream.add input_mailbox
                (Slack_gateway_state.Apps_connections_open_failed { error }))
      | Slack_gateway_state.Open_wss { url } ->
        let gen = Atomic.fetch_and_add connect_gen 1 + 1 in
        (match !conn_ref with
         | Some old_conn ->
           log_effect `Warn
             "Open_wss while conn_ref still Some; force-closing stale connection";
           Discord_wss_connection.close old_conn;
           conn_ref := None
         | None -> ());
        (* Connect off the drive loop so slow DNS/TLS handshakes never stall
           drive () and Wss_closed enqueueing cannot self-deadlock on a full
           bounded input_mailbox. *)
        Eio.Fiber.fork ~sw (fun () ->
          match
            Discord_wss_connection.connect
              ~liveness:(Discord_wss_connection.Ping_every ping_every_s) ~sw ~env ~url
          with
          | conn ->
            if Atomic.get connect_gen = gen then begin
              conn_ref := Some conn;
              Discord_wss_connection.spawn conn (fun () -> reader_loop conn)
            end else
              Discord_wss_connection.close conn
          | exception (Eio.Cancel.Cancelled _ as e) -> raise e
          | exception exn ->
            if Atomic.get connect_gen = gen then begin
              let reason = Printexc.to_string exn in
              log_effect `Warn
                (Printf.sprintf "slack wss connect failed: %s" reason);
              Eio.Stream.add input_mailbox
                (Slack_gateway_state.Wss_closed
                   { reason = "wss connect failed: " ^ reason })
            end)
      | Slack_gateway_state.Close_wss ->
        ignore (Atomic.fetch_and_add connect_gen 1);
        (match !conn_ref with
         | Some c -> Discord_wss_connection.close c
         | None -> ());
        conn_ref := None
      | Slack_gateway_state.Send_ack { envelope_id } -> (
        match !conn_ref with
        | None ->
          log_effect `Warn "Send_ack while conn_ref is None; dropping"
        | Some conn ->
          Discord_wss_connection.send_text conn (ack_payload envelope_id))
      | Slack_gateway_state.Emit_event delivery -> deliver_to_host on_event delivery
      | Slack_gateway_state.Emit_ambient delivery -> deliver_to_host on_ambient delivery
      | Slack_gateway_state.Emit_thread_message delivery ->
        deliver_to_host on_thread_message delivery
      | Slack_gateway_state.Schedule_backoff { delay_ms } ->
        Eio.Fiber.fork ~sw (fun () ->
            (* ±25% jitter, same shape as Discord_gateway_client. The FSM's
               delay_ms stays deterministic for testability; jitter belongs
               in the I/O layer to prevent thundering herd. *)
            let jitter_factor =
              let raw = Crypto_rng.generate 1 in
              let byte = Char.code raw.[0] in
              0.75 +. (0.5 *. (float_of_int byte /. 255.0))
            in
            let jittered_ms =
              int_of_float (float_of_int delay_ms *. jitter_factor)
            in
            Eio.Time.sleep clock (float_of_int jittered_ms /. 1000.0);
            Eio.Stream.add input_mailbox Slack_gateway_state.Backoff_elapsed)
      | Slack_gateway_state.Log { level; message } -> log_effect level message
    in

    let step_now input =
      let now = now_mono env in
      let (s', effects) =
        step_with_current_policy !state ~trigger_policy ~now_mono:now input
      in
      state := s';
      Slack_apps.set_connection app (Slack_gateway_state.state s');
      List.iter run_effect effects
    in

    step_now Slack_gateway_state.Connect_requested;

    let rec drive () =
      let input = Eio.Stream.take input_mailbox in
      step_now (input_to_step ~closed_by_other ~claim_hello !state input);
      drive ()
    in
    drive ()


module For_testing = struct
  let deliver = deliver
  let hand_over = hand_over
  let step_with_current_policy = step_with_current_policy
  let wss_url_of_response = wss_url_of_response
  let input_to_step = input_to_step
end

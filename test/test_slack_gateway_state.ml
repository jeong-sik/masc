(* Pure state-machine unit tests for Slack_gateway_state.

   No live WSS, no Eio. Drives Slack_gateway_state.step with typed inputs
   constructed in-process, and exercises parse_envelope / decode_event
   against fixture JSON. *)

open Alcotest
module S = Slack_gateway_state

(* ---------------------------------------------------------------- *)
(* Comparators (drop the float backoff_until_mono field, which is    *)
(* non-deterministic and irrelevant to transition correctness)       *)
(* ---------------------------------------------------------------- *)

let state_kind : S.connection_state -> string = function
  | S.Disconnected -> "disconnected"
  | S.Awaiting_hello -> "awaiting_hello"
  | S.Connected -> "connected"
  | S.Reconnect_pending _ -> "reconnect_pending"
  | S.Failed _ -> "failed"

let effect_summary : S.gateway_effect -> string = function
  | S.Apps_connections_open -> "apps_connections_open"
  | S.Open_wss _ -> "open_wss"
  | S.Close_wss -> "close_wss"
  | S.Send_ack _ -> "send_ack"
  | S.Report_invalid_bot_identity _ -> "report_invalid_bot_identity"
  | S.Emit_event _ -> "emit_event"
  | S.Emit_ambient _ -> "emit_ambient"
  | S.Emit_thread_message _ -> "emit_thread_message"
  | S.Schedule_backoff _ -> "schedule_backoff"
  | S.Log _ -> "log"

let effects_of t input =
  let (_t', effects) = S.step t ~now_mono:0.0 input in
  List.map effect_summary effects

let state_of t input =
  let (t', _effects) = S.step t ~now_mono:0.0 input in
  state_kind (S.state t')

let policy_equal a b =
  match (a, b) with
  | S.Mention_only, S.Mention_only -> true
  | S.Mention_or_thread, S.Mention_or_thread -> true
  | S.All, S.All -> true
  | _ -> false

let waits ~first ~max : S.reconnect_waits = { first_wait_sec = first; max_wait_sec = max }

let cfg ?(policy = S.All) ?bot_user_id ?(reconnect_waits = waits ~first:1.0 ~max:30.0) ()
  : S.config =
  { trigger_policy = policy; bot_user_id; reconnect_waits }

let mk_event_message ?(channel = "C1") ?(ts = "1700000000.000100")
    ?(user = "U1") ?(text = "hi") ?thread_ts ?(mentions = false) () =
  S.Message_create
    { channel_id = channel
    ; thread_ts
    ; user_id = user
    ; user_name = None
    ; text
    ; blocks = Slack_block_text.none
    ; ts
    ; parent_user_id = None
    ; mentioned_user_ids = []
    ; mentions_bot = mentions
    ; bot_id = None
    ; files = []; conversation = None; team_id = None; sender_team_id = None; context_entities = []
    }

(* ---------------------------------------------------------------- *)
(* Trigger policy                                                   *)
(* ---------------------------------------------------------------- *)

let test_parse_trigger_policy_accepts () =
  let cases =
    [ "mention_only", S.Mention_only
    ; "mention_or_thread", S.Mention_or_thread
    ; "all", S.All
    ]
  in
  List.iter
    (fun (input, expected) ->
      match S.parse_trigger_policy input with
      | Ok p when policy_equal p expected -> ()
      | Ok _ -> failf "parse_trigger_policy %S: wrong variant" input
      | Error msg -> failf "parse_trigger_policy %S: %s" input msg)
    cases

let test_parse_trigger_policy_rejects () =
  (* "all " is intentionally NOT here: parse_trigger_policy trims, so "all "
     is a valid [All] policy. Trim-tolerance is the contract. *)
  let bad = [ "mention"; "user_only:U123"; "everything"; "" ] in
  List.iter
    (fun input ->
      match S.parse_trigger_policy input with
      | Ok _ -> failf "expected Error for %S" input
      | Error _ -> ())
    bad

(* ---------------------------------------------------------------- *)
(* step: connection lifecycle                                       *)
(* ---------------------------------------------------------------- *)

let test_create_is_disconnected () =
  let t = S.create ~config:(cfg ()) in
  check string "fresh state" "disconnected" (state_kind (S.state t))

let test_connect_requested_opens_url () =
  let t = S.create ~config:(cfg ()) in
  check string "state -> awaiting_hello" "awaiting_hello"
    (state_of t S.Connect_requested);
  let (_t', effects) = S.step t ~now_mono:0.0 S.Connect_requested in
  check string "emits apps.connections.open" "apps_connections_open"
    (match effects with [ e ] -> effect_summary e | _ -> "wrong")

let test_open_url_after_fetch () =
  let t = S.create ~config:(cfg ()) in
  let (t, _) = S.step t ~now_mono:0.0 S.Connect_requested in
  check string "state stays awaiting_hello" "awaiting_hello"
    (state_of t (S.Apps_connections_open_succeeded { url = "wss://x" }));
  let (_t', effects) =
    S.step t ~now_mono:0.0
      (S.Apps_connections_open_succeeded { url = "wss://x" })
  in
  check string "emits Open_wss" "open_wss"
    (match effects with [ e ] -> effect_summary e | _ -> "wrong")

let test_hello_completes_handshake () =
  let t = S.create ~config:(cfg ()) in
  let (t, _) = S.step t ~now_mono:0.0 S.Connect_requested in
  let hello = { S.kind = S.Hello_env { app_id = None }; envelope_id = None; event = None } in
  check string "state -> connected" "connected"
    (state_of t (S.Envelope_received hello))

let full_connect () =
  let t = S.create ~config:(cfg ()) in
  let (t, _) = S.step t ~now_mono:0.0 S.Connect_requested in
  let hello = { S.kind = S.Hello_env { app_id = None }; envelope_id = None; event = None } in
  let (t, _) = S.step t ~now_mono:0.0 (S.Envelope_received hello) in
  t

let full_connect_config config =
  let t = S.create ~config in
  let (t, _) = S.step t ~now_mono:0.0 S.Connect_requested in
  let hello = { S.kind = S.Hello_env { app_id = None }; envelope_id = None; event = None } in
  let (t, _) = S.step t ~now_mono:0.0 (S.Envelope_received hello) in
  t

(* ---------------------------------------------------------------- *)
(* step: per-envelope ack (the type-level guarantee)                 *)
(* ---------------------------------------------------------------- *)

let env_events_api ?envelope_id event =
  { S.kind = S.Events_api_env; envelope_id; event = Some event }

let test_events_api_acks_and_emits_under_all () =
  let t = full_connect () in
  let env =
    env_events_api ~envelope_id:"E1" (mk_event_message ~mentions:false ())
  in
  let l = effects_of t (S.Envelope_received env) in
  check string "host admission owns ACK" "[emit_event]"
    ("[" ^ String.concat "; " l ^ "]")

let test_events_api_no_ack_without_envelope_id () =
  (* Slack never omits it for events_api, but if it does we must not crash. *)
  let t = full_connect () in
  let env = env_events_api (mk_event_message ()) in
  let effects = effects_of t (S.Envelope_received env) in
  check bool "no send_ack in effects" false (List.mem "send_ack" effects)

let test_refused_delivery_does_not_mark_original_seen () =
  let state = full_connect () in
  let envelope = env_events_api ~envelope_id:"original-envelope" (mk_event_message ()) in
  let state, first = S.step state ~now_mono:0.0 (S.Envelope_received envelope) in
  let _state, retry = S.step state ~now_mono:1.0 (S.Envelope_received envelope) in
  let check_original = function
    | [S.Emit_event {envelope_id; event=S.Message_create {ts;_}}] ->
      check (option string) "original envelope survives" (Some "original-envelope") envelope_id;
      check string "original source survives" "1700000000.000100" ts
    | _ -> fail "event was ACKed or suppressed before host durable receipt"
  in
  check_original first;
  check_original retry

let test_mention_only_suppresses_non_mention () =
  let t =
    S.create
      ~config:(cfg ~policy:S.Mention_only ~bot_user_id:"UBOT" ())
  in
  let (t, _) = S.step t ~now_mono:0.0 S.Connect_requested in
  let hello = { S.kind = S.Hello_env { app_id = None }; envelope_id = None; event = None } in
  let (t, _) = S.step t ~now_mono:0.0 (S.Envelope_received hello) in
  let env =
    env_events_api ~envelope_id:"E2" (mk_event_message ~mentions:false ())
  in
  let effects = effects_of t (S.Envelope_received env) in
  check bool "ambient admission precedes ACK" false (List.mem "send_ack" effects);
  check bool "no emit (not a mention)" false (List.mem "emit_event" effects)

let test_app_mention_is_a_mention () =
  let t =
    S.create
      ~config:(cfg ~policy:S.Mention_only ~bot_user_id:"UBOT" ())
  in
  let (t, _) = S.step t ~now_mono:0.0 S.Connect_requested in
  let hello = { S.kind = S.Hello_env { app_id = None }; envelope_id = None; event = None } in
  let (t, _) = S.step t ~now_mono:0.0 (S.Envelope_received hello) in
  let ev =
    S.App_mention
      { conversation = None; channel_id = "C1"
      ; thread_ts = None
      ; user_id = "U1"
      ; user_name = None
      ; text = "hey"
      ; blocks = Slack_block_text.none
      ; ts = "1"
      ; bot_id = None
      ; files = []
      ; team_id = None
      ; sender_team_id = None
      }
  in
  let env = env_events_api ~envelope_id:"E3" ev in
  let effects = effects_of t (S.Envelope_received env) in
  check bool "emit (app_mention is a mention)" true
    (List.mem "emit_event" effects)

(* The writer's own workspace, which a Slack link is found by: [user_team]
   in a Slack Connect channel, where [team] and the wrapper name the host;
   [team] elsewhere; nothing when the event names neither. *)
let test_events_carry_the_senders_own_workspace () =
  let event ?user_team ?team kind =
    `Assoc
      ([ ("type", `String kind); ("channel", `String "C1"); ("user", `String "U1")
       ; ("text", `String "<@UBOT> hi"); ("ts", `String "1700000000.000100") ]
       @ (match user_team with Some t -> [ ("user_team", `String t) ] | None -> [])
       @ (match team with Some t -> [ ("team", `String t) ] | None -> []))
  in
  let sender_team kind payload =
    match
      S.decode_event ~bot_user_id:(Some "UBOT") ~team_id:(Some "T0HOST") ~event_type:kind
        ~payload
    with
    | Ok (S.App_mention { sender_team_id; _ } | S.Message_create { sender_team_id; _ }) ->
      sender_team_id
    | Ok _ -> fail "expected a message or a mention"
    | Error e -> fail e
  in
  List.iter
    (fun kind ->
       check (option string) (kind ^ ": Slack Connect") (Some "T0HOME")
         (sender_team kind (event ~user_team:"T0HOME" ~team:"T0HOST" kind));
       check (option string) (kind ^ ": its own workspace") (Some "T0HOST")
         (sender_team kind (event ~team:"T0HOST" kind));
       check (option string) (kind ^ ": none named, not the wrapper's") None
         (sender_team kind (event kind)))
    [ "app_mention"; "message" ]

(* ---------------------------------------------------------------- *)
(* step: ambient lane                                               *)
(* ---------------------------------------------------------------- *)

let mk_event_reaction ?(channel = "C1") ?(message_ts = "1700000000.000100")
    ?(user = "U1") ?(reaction = "thumbsup") ?message_author_id () =
  S.Reaction_added
    { channel_id = channel; message_ts; user_id = user; reaction; message_author_id
    ; conversation = None; event_ts = "1700000001.000100"; team_id = None }

let test_non_passing_human_message_emits_ambient () =
  let t =
    full_connect_config (cfg ~policy:S.Mention_only ~bot_user_id:"UBOT" ())
  in
  let env =
    env_events_api ~envelope_id:"EA1" (mk_event_message ~mentions:false ())
  in
  let l = effects_of t (S.Envelope_received env) in
  check string "ambient host admission owns ACK" "[emit_ambient]"
    ("[" ^ String.concat "; " l ^ "]")

let test_passing_message_emits_event_not_ambient () =
  let t = full_connect () in
  let env =
    env_events_api ~envelope_id:"EA2" (mk_event_message ~mentions:false ())
  in
  let effects = effects_of t (S.Envelope_received env) in
  check bool "emit_event" true (List.mem "emit_event" effects);
  check bool "no emit_ambient" false (List.mem "emit_ambient" effects)

let test_bot_message_is_not_ambient () =
  let t =
    full_connect_config (cfg ~policy:S.Mention_only ~bot_user_id:"UBOT" ())
  in
  let ev =
    S.Message_create
      { channel_id = "C1"
      ; thread_ts = None
      ; user_id = "U2"
      ; user_name = None
      ; text = "bot echo"
      ; blocks = Slack_block_text.none
      ; ts = "1700000000.000300"
      ; parent_user_id = None
      ; mentioned_user_ids = []
      ; mentions_bot = false
      ; bot_id = Some "B1"
      ; files = []; conversation = None; team_id = None; sender_team_id = None; context_entities = []
      }
  in
  let env = env_events_api ~envelope_id:"EA3" ev in
  let effects = effects_of t (S.Envelope_received env) in
  check bool "acks" true (List.mem "send_ack" effects);
  check bool "no emit_event" false (List.mem "emit_event" effects);
  check bool "no emit_ambient (loop guard)" false
    (List.mem "emit_ambient" effects)

let test_human_reaction_emits_ambient () =
  let t =
    full_connect_config (cfg ~policy:S.Mention_only ~bot_user_id:"UBOT" ())
  in
  let env =
    env_events_api ~envelope_id:"EA4"
      (mk_event_reaction ~user:"U1" ~message_author_id:"U2" ())
  in
  let effects = effects_of t (S.Envelope_received env) in
  check bool "no emit_event on someone else's message" false
    (List.mem "emit_event" effects);
  check bool "emit_ambient" true (List.mem "emit_ambient" effects)

let test_reaction_on_the_bots_message_is_a_turn () =
  let effects policy =
    let t = full_connect_config (cfg ~policy ~bot_user_id:"UBOT" ()) in
    effects_of t
      (S.Envelope_received
         (env_events_api ~envelope_id:"EA6"
            (mk_event_reaction ~user:"U1" ~message_author_id:"UBOT" ())))
  in
  let turn policy = List.mem "emit_event" (effects policy) in
  check bool "under the default policy" true (turn S.Mention_or_thread);
  check bool "never under Mention_only" false (turn S.Mention_only);
  check bool "where it is only counted" true
    (List.mem "emit_ambient" (effects S.Mention_only))

let test_self_reaction_dropped () =
  let t = full_connect_config (cfg ~policy:S.All ~bot_user_id:"UBOT" ()) in
  let env =
    env_events_api ~envelope_id:"EA5"
      (mk_event_reaction ~user:"UBOT" ~message_author_id:"UBOT" ())
  in
  let effects = effects_of t (S.Envelope_received env) in
  check bool "acks" true (List.mem "send_ack" effects);
  check bool "no emit_event" false (List.mem "emit_event" effects);
  check bool "no emit_ambient (self echo)" false
    (List.mem "emit_ambient" effects)

(* ---------------------------------------------------------------- *)
(* step: reconnect                                                   *)
(* ---------------------------------------------------------------- *)

let test_disconnect_envelope_reconnects () =
  let t = full_connect () in
  let env =
    { S.kind = S.Disconnect_env { reason = "too_many_connections" }
    ; envelope_id = Some "E4"
    ; event = None
    }
  in
  check string "state -> reconnect_pending" "reconnect_pending"
    (state_of t (S.Envelope_received env));
  let effects = effects_of t (S.Envelope_received env) in
  check bool "acks the disconnect envelope" true (List.mem "send_ack" effects);
  check bool "closes the stale wss" true (List.mem "close_wss" effects);
  check bool "schedules backoff" true (List.mem "schedule_backoff" effects)

let test_backoff_elapsed_reopens_url () =
  let t = full_connect () in
  let env =
    { S.kind = S.Disconnect_env { reason = "x" }
    ; envelope_id = Some "E5"
    ; event = None
    }
  in
  let (t, _) = S.step t ~now_mono:0.0 (S.Envelope_received env) in
  check string "state -> awaiting_hello (fresh apps.connections.open)"
    "awaiting_hello" (state_of t S.Backoff_elapsed);
  let (_t', effects) = S.step t ~now_mono:0.0 S.Backoff_elapsed in
  check string "emits apps.connections.open" "apps_connections_open"
    (match effects with [ e ] -> effect_summary e | _ -> "wrong")

let test_wss_closed_in_awaiting_hello_reconnects () =
  (* A connect-time failure surfaces as Wss_closed in Awaiting_hello. *)
  let t = S.create ~config:(cfg ()) in
  let (t, _) = S.step t ~now_mono:0.0 S.Connect_requested in
  check string "state -> reconnect_pending" "reconnect_pending"
    (state_of t (S.Wss_closed { reason = "tls handshake" }));
  let closes_and_waits = [ "close_wss"; "schedule_backoff"; "log" ] in
  check (list string) "closes socket and schedules backoff" closes_and_waits
    (effects_of t (S.Wss_closed { reason = "tls handshake" }));
  check (list string) "a connection Slack ended is closed here too" closes_and_waits
    (effects_of (full_connect ()) (S.Wss_closed { reason = "eof" }))

let test_hello_timeout_in_awaiting_hello_closes_and_reconnects () =
  let idle = S.create ~config:(cfg ()) in
  let awaiting, _ = S.step idle ~now_mono:0.0 S.Connect_requested in
  let awaiting, _ =
    S.step awaiting ~now_mono:1.0
      (S.Apps_connections_open_succeeded { url = "wss://slack.example/1" })
  in
  let timed_out, effects = S.step awaiting ~now_mono:31.0 S.Hello_timeout in
  check string "state -> reconnect_pending" "reconnect_pending"
    (state_kind (S.state timed_out));
  check (list string) "closes socket and schedules backoff"
    [ "close_wss"; "schedule_backoff"; "log" ]
    (List.map effect_summary effects);
  (* Ignored outside Awaiting_hello *)
  check string "connected ignores Hello_timeout" "connected"
    (state_of (full_connect ()) S.Hello_timeout);
  check string "disconnected ignores Hello_timeout" "disconnected"
    (state_of idle S.Hello_timeout)

(* The waits come from [slack_socket] in runtime.toml: they double from the
   first up to the longest, with no fixed number of doublings in between. *)
let test_reconnect_waits_double_up_to_the_longest () =
  let waits_for w = List.map (S.next_wait_sec w) [ 0; 1; 2; 3; 4; 5; 6; 7; 8 ] in
  check (list (float 0.)) "1 s up to 30 s"
    [ 1.0; 2.0; 4.0; 8.0; 16.0; 30.0; 30.0; 30.0; 30.0 ]
    (waits_for (waits ~first:1.0 ~max:30.0));
  check (list (float 0.)) "a longest past 32 s is reached"
    [ 1.0; 2.0; 4.0; 8.0; 16.0; 32.0; 64.0; 100.0; 100.0 ]
    (waits_for (waits ~first:1.0 ~max:100.0));
  check (list (float 0.)) "a first wait past the longest waits the longest"
    [ 5.0; 5.0 ]
    (List.map (S.next_wait_sec (waits ~first:10.0 ~max:5.0)) [ 0; 1 ]);
  check (float 0.) "a long run of failures stays at the longest" 30.0
    (S.next_wait_sec (waits ~first:1.0 ~max:30.0) max_int)

let test_a_reconnect_waits_the_configured_first_wait () =
  let config = cfg ~reconnect_waits:(waits ~first:0.25 ~max:4.0) () in
  let t = S.create ~config in
  let (t, _) = S.step t ~now_mono:10.0 S.Connect_requested in
  let delays t =
    List.filter_map
      (function S.Schedule_backoff { delay_sec } -> Some delay_sec | _ -> None)
      (snd (S.step t ~now_mono:10.0 (S.Wss_closed { reason = "reset" })))
  in
  check (list (float 0.)) "the first wait" [ 0.25 ] (delays t);
  match S.state (fst (S.step t ~now_mono:10.0 (S.Wss_closed { reason = "reset" }))) with
  | S.Reconnect_pending { backoff_until_mono; _ } ->
    check (float 0.) "pending until now plus the first wait" 10.25 backoff_until_mono
  | _ -> fail "a closed connection waits to reconnect"

(* RFC a-keeper-has-its-own-slack-app §3.3: a Keeper's own app does not
   retry a refusal forever. *)
let test_refused_open_closes_the_app () =
  let keeper_app =
    fst (S.step (S.create ~config:(cfg ())) ~now_mono:0.0 S.Connect_requested)
  in
  let refused error = S.Apps_connections_open_failed { error } in
  let revoked = Slack_app.Slack_api (Slack_app.slack_api_error_of_string "token_revoked") in
  check string "a revoked token closes a Keeper's app" "failed"
    (state_of keeper_app (refused revoked));
  check (list string) "and drops any connect in flight, without a backoff"
    [ "close_wss"; "log" ] (effects_of keeper_app (refused revoked));
  check string "an unknown status closes it too" "failed"
    (state_of keeper_app (refused (Slack_app.Http_status { code = 404; body = "" })));
  check string "a rate limit still retries" "reconnect_pending"
    (state_of keeper_app (refused Slack_app.Rate_limited))

(* RFC a-keeper-has-its-own-slack-app §3.3: a wrong app id closes the app
   from any live phase, and what is still queued is neither delivered nor
   ACKed. Nothing leaves [Failed]. *)
let test_identity_rejection_closes_and_drops_the_rest () =
  let rejected = S.Identity_rejected Slack_app.App_id_mismatch in
  let connected = full_connect () in
  let closed, effects = S.step connected ~now_mono:0.0 rejected in
  check string "connected -> failed" "failed" (state_kind (S.state closed));
  check (list string) "closes the socket" [ "close_wss"; "log" ]
    (List.map effect_summary effects);
  let queued = env_events_api ~envelope_id:"E9" (mk_event_message ()) in
  let after = effects_of closed (S.Envelope_received queued) in
  check (list string) "a queued envelope is only logged: not ACKed, not delivered" [ "log" ] after;
  check string "a backoff does not reopen it" "failed" (state_of closed S.Backoff_elapsed);
  check string "nor a connect request" "failed" (state_of closed S.Connect_requested);
  let pending, _ =
    S.step connected ~now_mono:0.0 (S.Wss_closed { reason = "refresh" })
  in
  check string "reconnect pending -> failed" "failed" (state_of pending rejected);
  let opening, _ = S.step (S.create ~config:(cfg ())) ~now_mono:0.0 S.Connect_requested in
  check string "awaiting hello -> failed" "failed"
    (state_of opening (S.Identity_rejected Slack_app.Hello_without_app_id));
  check string "a gateway not started stays disconnected" "disconnected"
    (state_of (S.create ~config:(cfg ())) rejected)

(* RFC a-keeper-has-its-own-slack-app §3.3 step 6: the socket loop steps on
   [Identity_rejected] in place of the input it took once another app closed
   this one, and in place of a [hello] whose claim the app table refused. A
   closed app takes its inputs as they are, so a queued envelope is only
   logged. *)
let test_the_loop_closes_on_another_apps_hello () =
  let to_step = Slack_socket_client.For_testing.input_to_step in
  let no_claim ~app_id:_ = fail "only a hello in awaiting_hello is claimed" in
  let not_closed () = None in
  let label = function
    | S.Identity_rejected Slack_app.App_id_mismatch -> "rejected: app id mismatch"
    | S.Identity_rejected (Slack_app.Same_app_as { keeper_name; _ }) ->
      "rejected: same as " ^ keeper_name
    | S.Identity_rejected Slack_app.Hello_without_app_id -> "rejected: other"
    | S.Envelope_received _ -> "envelope"
    | S.Backoff_elapsed -> "backoff"
    | S.Connect_requested | S.Apps_connections_open_succeeded _ | S.Apps_connections_open_failed _
    | S.Envelope_parse_error _ | S.Wss_closed _ | S.Hello_timeout ->
      "other"
  in
  let queued = S.Envelope_received (env_events_api ~envelope_id:"E9" (mk_event_message ())) in
  let connected = full_connect () in
  check string "an open app takes its input" "envelope"
    (label (to_step ~closed_by_other:not_closed ~claim_hello:no_claim connected queued));
  let closed_by_other () = Some (Slack_app.Same_app_as { keeper_name = "other"; app_id = "A1" }) in
  let rejected = to_step ~closed_by_other ~claim_hello:no_claim connected queued in
  check string "another app's hello replaces the input" "rejected: same as other" (label rejected);
  let closed, effects = S.step connected ~now_mono:0.0 rejected in
  check (list string) "and closes the socket" [ "close_wss"; "log" ] (List.map effect_summary effects);
  let next = to_step ~closed_by_other ~claim_hello:no_claim closed queued in
  check string "a closed app takes its input" "envelope" (label next);
  check (list string) "which is only logged: not ACKed, not delivered" [ "log" ] (effects_of closed next);
  let pending, _ = S.step connected ~now_mono:0.0 (S.Wss_closed { reason = "refresh" }) in
  check string "a reconnecting app closes too" "rejected: same as other"
    (label (to_step ~closed_by_other ~claim_hello:no_claim pending S.Backoff_elapsed));
  let awaiting, _ = S.step (S.create ~config:(cfg ())) ~now_mono:0.0 S.Connect_requested in
  let hello app_id = S.Envelope_received { S.kind = S.Hello_env { app_id }; envelope_id = None; event = None } in
  let claims = ref [] in
  let claim verdict ~app_id =
    claims := app_id :: !claims;
    verdict
  in
  check string "a refused claim rejects the hello" "rejected: app id mismatch"
    (label
       (to_step ~closed_by_other:not_closed ~claim_hello:(claim (Error Slack_app.App_id_mismatch))
          awaiting (hello (Some "A2"))));
  check string "an accepted claim keeps the hello" "envelope"
    (label (to_step ~closed_by_other:not_closed ~claim_hello:(claim (Ok ())) awaiting (hello (Some "A1"))));
  check (list (option string)) "each hello's app id is claimed" [ Some "A1"; Some "A2" ] !claims;
  check string "another input while awaiting hello is not claimed" "other"
    (label
       (to_step ~closed_by_other:not_closed ~claim_hello:no_claim awaiting
          (S.Wss_closed { reason = "eof" })))

(* ---------------------------------------------------------------- *)
(* The app table: a hello's app id against the other apps            *)
(* (RFC a-keeper-has-its-own-slack-app §3.3 steps 4–6)               *)
(* ---------------------------------------------------------------- *)

module Apps = Slack_apps

let same_as name = Slack_app.Same_app_as { keeper_name = name; app_id = "A1" }
let bot app_id = { Slack_app.bot_user_id = "UBOT"; team_id = "T1"; bot_app_id = app_id; bot_name = None; team_name = None }

let entry_label name =
  match Apps.keeper_app ~keeper_name:name with
  | None -> "none"
  | Some (Slack_app.Not_started _) -> "not started"
  | Some (Slack_app.Started Slack_app.Verifying) -> "verifying"
  | Some (Slack_app.Started (Slack_app.Open { connected = true; _ })) -> "open"
  | Some (Slack_app.Started (Slack_app.Open { connected = false; _ })) -> "open, disconnected"
  | Some (Slack_app.Started (Slack_app.Closed reason)) ->
    "closed: " ^ Slack_app.close_reason_to_string reason

let verdict_label = function
  | Ok () -> "open"
  | Error rejection -> "closed: " ^ Slack_app.close_reason_to_string (Slack_app.Identity rejection)

let fresh_table names =
  Apps.set_keeper_apps ~folder_problems:[]
    (List.map (fun name -> (name, Apps.Starting { bot_token = "xoxb-" ^ name })) names)

let test_file_lookup_cannot_replace_another_registration () =
  let keeper_name = "file" in
  let bot_token = "xoxb-file" in
  let verify = Apps.verify_file_bot ~keeper_name ~bot_token in
  let claimant app_id = Apps.app_claimant ~except_keeper:"other" ~app_id in
  fresh_table [ keeper_name ];
  let replaced = verify ~identify:(fun ~bot_token:_ ~on_scopes ->
    Apps.upsert_keeper_app ~keeper_name (Apps.Starting { bot_token });
    on_scopes (Some [ "old" ]);
    Ok (bot "old"))
  in
  check bool "same token, different file slot" true (Option.is_none replaced);
  check (option string) "no stale reservation" None (claimant "old");
  (match (Apps.snapshot ()).keepers with
   | [ slot ] -> check (option (list string)) "no stale scopes" None slot.granted_scopes
   | _ -> fail "replacement lost");
  let replaced = verify ~identify:(fun ~bot_token:_ ~on_scopes:_ ->
    Apps.upsert_keeper_app ~keeper_name (Apps.Bot_checked { bot_token = "replacement"; bot = bot "new" });
    Ok (bot "old"))
  in
  check bool "the stale result starts no socket" true (Option.is_none replaced);
  check (option string) "the replacement keeps its app" (Some keeper_name) (claimant "new");
  check bool "the replacement must still match its hello" true
    (Result.is_error (Apps.claim_keeper_hello ~keeper_name ~bot:(bot "old") ~app_id:(Some "old")));
  check (option string) "a wrong hello cannot release the checked app" (Some keeper_name) (claimant "new");
  Apps.upsert_keeper_app ~keeper_name (Apps.Starting { bot_token = "another" });
  check (option string) "reconfiguration releases the claim" None (claimant "new");
  check bool "old token cannot verify a fresh slot" true
    (Option.is_none (verify ~identify:(fun ~bot_token:_ ~on_scopes:_ -> fail "wrong token")))

let test_hello_checks_run_in_order () =
  fresh_table [ "nameless"; "crossed"; "holder" ];
  check string "another Keeper app opens on A2" "open"
    (verdict_label (Apps.claim_keeper_hello ~keeper_name:"holder" ~bot:(bot "A2") ~app_id:(Some "A2")));
  check string "a Keeper app's hello without an app id closes it"
    "closed: Slack's hello named no app id"
    (verdict_label (Apps.claim_keeper_hello ~keeper_name:"nameless" ~bot:(bot "A1") ~app_id:None));
  check string "an app-level token of another app closes it"
    "closed: the app-level token and the bot token belong to different Slack apps"
    (verdict_label
       (Apps.claim_keeper_hello ~keeper_name:"crossed" ~bot:(bot "A1") ~app_id:(Some "A2")));
  check string "and the table says so" (verdict_label (Error Slack_app.App_id_mismatch))
    (entry_label "crossed");
  (* [crossed]'s hello named A2, the open app of [holder]: the mismatch is
     checked first, so only [crossed] closes. *)
  check string "the app that holds that app id stays open" "open" (entry_label "holder")

let test_two_keeper_apps_on_one_app_both_close () =
  fresh_table [ "first"; "second" ];
  check string "the first hello opens" "open"
    (verdict_label (Apps.claim_keeper_hello ~keeper_name:"first" ~bot:(bot "A1") ~app_id:(Some "A1")));
  check string "the second names the first"
    (verdict_label (Error (same_as "first")))
    (verdict_label
       (Apps.claim_keeper_hello ~keeper_name:"second" ~bot:(bot "A1") ~app_id:(Some "A1")));
  check string "and closes the first too"
    (verdict_label (Error (same_as "second")))
    (entry_label "first");
  check bool "the first learns it on its next input" true
    (Option.is_some (Apps.closed_by_other ~keeper_name:"first"));
  check string "a later hello of the first stays closed"
    (verdict_label (Error (same_as "second")))
    (verdict_label (Apps.claim_keeper_hello ~keeper_name:"first" ~bot:(bot "A1") ~app_id:(Some "A1")))

let test_later_keepers_cannot_reopen_a_contested_app () =
  let claim name id = Apps.claim_keeper_hello ~keeper_name:name ~bot:(bot id) ~app_id:(Some id) in
  let is_conflict = function
    | Error (Slack_app.Same_app_as _) -> true
    | Error (Slack_app.Hello_without_app_id | Slack_app.App_id_mismatch) | Ok () -> false
  in
  fresh_table [ "alpha"; "beta"; "gamma"; "unrelated" ];
  check bool "first opens" true (Result.is_ok (claim "alpha" "A1"));
  check bool "second closes both" true (is_conflict (claim "beta" "A1"));
  check bool "a third file cannot become the sole owner" true (is_conflict (claim "gamma" "A1"));
  List.iter (fun keeper_name ->
    check bool (keeper_name ^ " is refused") true (is_conflict (claim keeper_name "A1"));
    check bool "no connected bot" false (Apps.connected_for_keeper ~keeper_name))
    [ "alpha"; "beta"; "gamma" ];
  check bool "another ID opens" true (Result.is_ok (claim "unrelated" "A2"));
  Apps.remove_keeper_app ~keeper_name:"alpha";
  Apps.upsert_keeper_app ~keeper_name:"beta" (Apps.Starting { bot_token = "replacement" });
  check bool "remaining claimant keeps the ID contested" true (is_conflict (claim "beta" "A1"));
  Apps.remove_keeper_app ~keeper_name:"gamma";
  Apps.upsert_keeper_app ~keeper_name:"beta" (Apps.Starting { bot_token = "only" });
  check bool "single remaining file may be reloaded" true (Result.is_ok (claim "beta" "A1"))

let test_three_keepers_claim_simultaneously () =
  let names = [ "first"; "second"; "third" ] in
  fresh_table names;
  let gate = Atomic.make false in
  let claim keeper_name =
    while not (Atomic.get gate) do Domain.cpu_relax () done;
    Apps.claim_keeper_hello ~keeper_name ~bot:(bot "A") ~app_id:(Some "A")
  in
  let left = Domain.spawn (fun () -> claim "first") in
  let right = Domain.spawn (fun () -> claim "second") in
  Atomic.set gate true;
  let here = claim "third" in
  let results = [ here; Domain.join left; Domain.join right ] in
  check int "only the first claim could open" 1 (List.length (List.filter Result.is_ok results));
  List.iter (fun keeper_name ->
    (* The previous connection may announce itself between the other
       socket committing its hello and the closed loop observing it. *)
    Apps.set_connection ~keeper_name S.Connected;
    check bool "each socket is told to close" true
      (Option.is_some (Apps.closed_by_other ~keeper_name))) names;
  let slots = (Apps.snapshot ()).keepers in
  check int "all three retained" 3 (List.length slots);
  List.iter (fun (slot : Apps.keeper_app_snapshot) ->
    match slot.entry, slot.gateway_state with
    | Started (Closed (Identity (Same_app_as peer))), S.Failed (Identity (Same_app_as failed)) ->
      check string "same conflicting file" peer.keeper_name failed.keeper_name;
      check bool "different peer" true (not (String.equal peer.keeper_name slot.keeper_name));
      check string "claimed ID" "A" failed.app_id
    | _ -> fail "a slot or socket reopened after a concurrent claim") slots

let test_a_reconnect_cannot_switch_bot_identity () =
  let keeper_name = "fixed" in
  let open_as bot = Apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) in
  List.iter (fun changed ->
    fresh_table [ keeper_name ];
    check bool "first hello" true (Result.is_ok (open_as (bot "A")));
    check bool "a rename preserves identity" true
      (Result.is_ok (open_as { (bot "A") with bot_name = Some "renamed" }));
    check string "reconfigure to change identity"
      (verdict_label (Error Slack_app.App_id_mismatch)) (verdict_label (open_as changed)))
    [ bot "B"; { (bot "A") with team_id = "T2" }; { (bot "A") with bot_user_id = "U2" } ]

let test_a_keeper_app_follows_its_connection () =
  fresh_table [ "follower" ];
  let set_connection = Apps.set_connection ~keeper_name:"follower" in
  ignore (Apps.claim_keeper_hello ~keeper_name:"follower" ~bot:(bot "F1") ~app_id:(Some "F1"));
  set_connection S.Connected;
  check string "open after hello" "open" (entry_label "follower");
  set_connection (S.Reconnect_pending { backoff_until_mono = 1.0; reason = "refresh" });
  check string "stays open while reconnecting" "open, disconnected" (entry_label "follower");
  let refused = Slack_app.Rejected (Slack_app.Http_status { code = 404; body = "" }) in
  set_connection (S.Failed refused);
  check string "a failed connection closes it"
    ("closed: " ^ Slack_app.close_reason_to_string refused)
    (entry_label "follower");
  set_connection S.Connected;
  check string "nothing reopens a closed app"
    ("closed: " ^ Slack_app.close_reason_to_string refused)
    (entry_label "follower")

(* ---------------------------------------------------------------- *)
(* parse_envelope / decode_event                                     *)
(* ---------------------------------------------------------------- *)

(* RFC a-keeper-has-its-own-slack-app §3.3: the hello names the app the
   app-level token belongs to. A hello without one is still a hello. *)
let test_parse_envelope_hello () =
  let app_id_of json =
    match S.parse_envelope ~bot_user_id:None json with
    | Ok { S.kind = S.Hello_env { app_id }; _ } -> app_id
    | Ok _ -> fail "hello parsed to wrong kind"
    | Error e -> failf "hello parse error: %s" e
  in
  let hello connection_info =
    `Assoc (("type", `String "hello") :: connection_info)
  in
  check (option string) "connection_info.app_id" (Some "A0APP")
    (app_id_of (hello [ ("connection_info", `Assoc [ ("app_id", `String "A0APP") ]) ]));
  check (option string) "no connection_info" None (app_id_of (hello []));
  check (option string) "an empty app id is none" None
    (app_id_of (hello [ ("connection_info", `Assoc [ ("app_id", `String "") ]) ]))

let test_parse_envelope_events_api_message () =
  let json =
    `Assoc
      [ ("type", `String "events_api")
      ; ("envelope_id", `String "EE1")
      ; ( "payload"
        , `Assoc
            [ ("type", `String "event_callback")
            ; ("team_id", `String "T1")
            ; ( "event"
              , `Assoc
                  [ ("type", `String "message")
                  ; ("channel", `String "C9")
                  ; ("user", `String "U9")
                  ; ("text", `String "hello bot")
                  ; ("ts", `String "1700000000.000200")
                  ] )
            ] )
      ]
  in
  match S.parse_envelope ~bot_user_id:None json with
  | Ok { S.kind = S.Events_api_env; envelope_id = Some "EE1"; event = Some _ } ->
    ()
  | Ok _ -> fail "events_api message: kind/event/envelope_id mismatch"
  | Error e -> failf "events_api parse error: %s" e

(* Slack guarantees only [id] on a file object. [name] may be null, and
   [permalink]/[url_private] need the files:read scope this app does not hold,
   so a file with almost nothing on it is the normal case, not corruption. *)

let contains haystack needle =
  let hn = String.length haystack and nn = String.length needle in
  let rec at i = i + nn <= hn && (String.sub haystack i nn = needle || at (i + 1)) in
  at 0

let message_with_files ?(text = "") files =
  `Assoc
    [ ("type", `String "events_api")
    ; ("envelope_id", `String "EE9")
    ; ( "payload"
      , `Assoc
          [ ("type", `String "event_callback")
          ; ("team_id", `String "T1")
          ; ( "event"
            , `Assoc
                [ ("type", `String "message")
                ; ("channel", `String "C9")
                ; ("user", `String "U9")
                ; ("text", `String text)
                ; ("ts", `String "1700000000.000200")
                ; ("files", `List files)
                ] )
          ] )
    ]

let files_of ?text items =
  match S.parse_envelope ~bot_user_id:None (message_with_files ?text items) with
  | Ok { S.event = Some (S.Message_create { files; _ }); _ } -> files
  | Ok _ -> fail "expected a message event"
  | Error e -> failf "parse error: %s" e

let test_decode_file_with_everything () =
  match
    files_of
      [ `Assoc
          [ ("id", `String "F1")
          ; ("name", `String "shot.png")
          ; ("mimetype", `String "image/png")
          ; ("size", `Int 4211)
          ; ("permalink", `String "https://x.slack.com/files/F1")
          ; ("file_access", `String "visible")
          ; ("url_private", `String "https://files.slack.com/files-pri/T1-F1/shot.png")
          ; ( "url_private_download"
            , `String "https://files.slack.com/files-pri/T1-F1/download/shot.png" )
          ]
      ]
  with
  | [ f ] ->
    Alcotest.(check string) "id" "F1" f.S.if_id;
    Alcotest.(check (option string)) "name" (Some "shot.png") f.S.if_name;
    Alcotest.(check (option int)) "size" (Some 4211) f.S.if_size;
    Alcotest.(check (option string))
      "mimetype" (Some "image/png") f.S.if_mimetype;
    Alcotest.(check bool)
      "access" true
      (f.S.if_access = Some S.Visible);
    Alcotest.(check (option string))
      "url_private"
      (Some "https://files.slack.com/files-pri/T1-F1/shot.png")
      f.S.if_url_private;
    Alcotest.(check (option string))
      "url_private_download"
      (Some "https://files.slack.com/files-pri/T1-F1/download/shot.png")
      f.S.if_url_private_download;
    Alcotest.(check (option string))
      "download_url prefers url_private_download"
      (Some "https://files.slack.com/files-pri/T1-F1/download/shot.png")
      (Slack_file_object.download_url f)
  | other -> failf "expected one file, got %d" (List.length other)

let test_decode_file_download_url_falls_back_to_url_private () =
  match
    files_of
      [ `Assoc
          [ ("id", `String "F4")
          ; ("mimetype", `String "image/jpeg")
          ; ("url_private", `String "https://files.slack.com/files-pri/T1-F4/photo.jpg")
          ; ("url_private_download", `String "   ")
          ]
      ]
  with
  | [ f ] ->
    Alcotest.(check (option string))
      "blank url_private_download becomes None" None f.S.if_url_private_download;
    Alcotest.(check (option string))
      "falls back to url_private"
      (Some "https://files.slack.com/files-pri/T1-F4/photo.jpg")
      (Slack_file_object.download_url f)
  | other -> failf "expected one file, got %d" (List.length other)

(* Only [id] is promised, so an id-only file is kept and described as best we
   can rather than dropped. *)
let test_decode_file_with_only_an_id () =
  match files_of [ `Assoc [ ("id", `String "F2") ] ] with
  | [ f ] ->
    Alcotest.(check string) "id" "F2" f.S.if_id;
    Alcotest.(check (option string)) "no name" None f.S.if_name;
    Alcotest.(check (option int)) "no size" None f.S.if_size
  | other -> failf "expected one file, got %d" (List.length other)

(* Without an id there is nothing to name or fetch later. *)
let test_decode_file_without_an_id_is_dropped () =
  Alcotest.(check int)
    "dropped" 0
    (List.length (files_of [ `Assoc [ ("name", `String "orphan.txt") ] ]))

(* Slack documents [visible] and [check_file_info] but does not enumerate the
   field, so an unseen value is carried through, not folded into either. *)
let test_decode_unknown_file_access_is_carried () =
  match
    files_of
      [ `Assoc
          [ ("id", `String "F3"); ("file_access", `String "some_future_value") ]
      ]
  with
  | [ f ] ->
    Alcotest.(check bool)
      "carried verbatim" true
      (f.S.if_access = Some (S.Unknown_access "some_future_value"))
  | other -> failf "expected one file, got %d" (List.length other)

let test_malformed_file_access_keeps_the_listing () =
  List.iter (fun fields ->
    let item = `Assoc (["id", `String "F7"; "name", `String "notes.md"] @ fields) in
    match files_of [item] with
    | [file] ->
      Alcotest.(check string) "keep the handle for files.info" "F7" file.S.if_id;
      Alcotest.(check (option string)) "preserve the name" (Some "notes.md") file.S.if_name;
      Alcotest.(check bool) "visibility remains unconfirmed" false
        (Slack_file_object.access_permits_read file)
    | _ -> fail "the file disappeared from the event")
    [ ["file_access", `String ""]; ["file_access", `Null]; ["file_access", `Int 1]
    ; ["file_access", `String "visible"; "file_access", `String "visible"] ]

let test_message_with_no_files_decodes_empty () =
  match
    S.parse_envelope ~bot_user_id:None
      (`Assoc
        [ ("type", `String "events_api")
        ; ("envelope_id", `String "EE8")
        ; ( "payload"
          , `Assoc
              [ ("type", `String "event_callback")
              ; ( "event"
                , `Assoc
                    [ ("type", `String "message")
                    ; ("channel", `String "C9")
                    ; ("user", `String "U9")
                    ; ("text", `String "words only")
                    ; ("ts", `String "1700000000.000200")
                    ] )
              ] )
        ])
  with
  | Ok { S.event = Some (S.Message_create { files = []; _ }); _ } -> ()
  | Ok _ -> fail "expected a message with no files"
  | Error e -> failf "parse error: %s" e

(* The bug this closes: a file posted with no message left [text] empty and the
   gateway threw the whole thing away as blank. *)
let test_file_only_message_is_not_blank () =
  let body =
    S.text_with_files
      ~text:""
      ~files:
        [ { S.if_id = "F1"
          ; if_name = Some "shot.png"
          ; if_mimetype = Some "image/png"
          ; if_size = Some 4211
          ; if_permalink = Some "https://x.slack.com/files/F1"
          ; if_access = Some S.Visible
          ; if_url_private = None
          ; if_url_private_download = None; if_creator = None; if_preview_url = None
          }
        ]
  in
  Alcotest.(check bool) "not blank" false (String.trim body = "");
  Alcotest.(check bool) "names it" true (contains body "shot.png");
  Alcotest.(check bool)
    "points at it" true (contains body "https://x.slack.com/files/F1")

let test_unnamed_file_still_says_something () =
  let body =
    S.text_with_files
      ~text:""
      ~files:
        [ { S.if_id = "F2"
          ; if_name = None
          ; if_mimetype = None
          ; if_size = None
          ; if_permalink = None
          ; if_access = None
          ; if_url_private = None
          ; if_url_private_download = None; if_creator = None; if_preview_url = None
          }
        ]
  in
  Alcotest.(check bool) "not blank" false (String.trim body = "");
  Alcotest.(check bool) "falls back to the id" true (contains body "F2")

(* Slack Connect withholds the metadata until the app asks for it. Saying so
   beats showing a blank where a name would go. *)
let test_connect_file_says_only_its_id_came () =
  let body =
    S.text_with_files
      ~text:""
      ~files:
        [ { S.if_id = "F3"
          ; if_name = None
          ; if_mimetype = None
          ; if_size = None
          ; if_permalink = None
          ; if_access = Some S.Check_file_info
          ; if_url_private = None
          ; if_url_private_download = None; if_creator = None; if_preview_url = None
          }
        ]
  in
  Alcotest.(check string) "names the ID and where the file is from"
    "[file] (unnamed file F3) \xc2\xb7 from Slack Connect, which first sends only a file's ID"
    body

let test_text_only_message_is_untouched () =
  Alcotest.(check string)
    "unchanged" "just words"
    (S.text_with_files ~text:"just words" ~files:[])

let test_file_caption_keeps_paragraphs () =
  let text = "    첫 줄\n    둘째 줄  \n\n" in
  let files =
    [ { S.if_id = "F1"; if_name = Some "notes.txt"; if_mimetype = None
      ; if_size = None; if_permalink = None; if_access = None
      ; if_url_private = None; if_url_private_download = None; if_creator = None; if_preview_url = None } ]
  in
  check string "caption and file boundary" (text ^ "\n[file] notes.txt")
    (S.text_with_files ~text ~files);
  check string "whitespace-only caption stays absent" "[file] notes.txt"
    (S.text_with_files ~text:" \n\t " ~files)

let test_parse_envelope_events_api_missing_payload_rejected () =
  let json = `Assoc [ ("type", `String "events_api") ] in
  match S.parse_envelope ~bot_user_id:None json with
  | Ok _ -> fail "events_api missing payload must be Error"
  | Error _ -> ()

let test_parse_envelope_events_api_missing_event_rejected () =
  let json =
    `Assoc
      [ ("type", `String "events_api")
      ; ("payload", `Assoc [ ("type", `String "event_callback") ])
      ]
  in
  match S.parse_envelope ~bot_user_id:None json with
  | Ok _ -> fail "events_api event_callback missing event must be Error"
  | Error _ -> ()

(* The shape Slack sends when it refreshes a connection: [reason] sits
   beside [type], and there is no payload. *)
let test_parse_envelope_disconnect_reads_top_level_reason () =
  let disconnect fields = `Assoc (("type", `String "disconnect") :: fields) in
  (match
     S.parse_envelope ~bot_user_id:None
       (disconnect
          [ ("reason", `String "refresh_requested")
          ; ("debug_info", `Assoc [ ("host", `String "wss-111.slack.com") ])
          ])
   with
   | Ok { S.kind = S.Disconnect_env { reason }; _ } ->
     check string "reason" "refresh_requested" reason
   | Ok _ -> fail "disconnect parsed to wrong kind"
   | Error e -> failf "disconnect parse error: %s" e);
  match S.parse_envelope ~bot_user_id:None (disconnect []) with
  | Ok _ -> fail "disconnect without reason must be Error"
  | Error _ -> ()

let test_parse_envelope_unknown_type_rejected () =
  let json = `Assoc [ ("type", `String "totally_unknown") ] in
  match S.parse_envelope ~bot_user_id:None json with
  | Ok _ -> fail "unknown envelope type must be Error"
  | Error _ -> ()

let test_decode_blank_optional_message_fields () =
  List.iter (fun markers ->
    let payload = `Assoc
        ([ "channel", `String "C1"; "user", `String "U2"; "ts", `String "1700000000.000400" ]
         @ List.map (fun marker -> "bot_id", marker) markers) in
    List.iter (fun event_type ->
      match S.decode_event ~bot_user_id:None ~team_id:None ~event_type ~payload with
      | Ok (S.Ignored_event _) -> ()
      | _ -> fail "an invalid bot marker must not reach a person or start a retry")
      ["message"; "app_mention"])
    [[`Bool false]; [`Null]; [`String "B1"; `String "B2"]];
  let profile_only = `Assoc
      [ "channel", `String "C1"; "user", `String "U2"; "ts", `String "1700000000.000400"
      ; "bot_profile", `Assoc ["id", `String "B1"; "team_id", `String "T1"] ] in
  let read event_type =
    S.decode_event ~bot_user_id:None ~team_id:None ~event_type ~payload:profile_only in
  (match read "message", read "app_mention" with
   | Ok (S.Message_create { bot_id = Some "B1"; sender_team_id = Some "T1"; _ }),
     Ok (S.Ignored_event (S.Invalid_bot_identity _)) -> ()
   | _ -> fail "read a bot post without starting a handoff or treating it as a person");
  let body = Yojson.Safe.to_string (`Assoc
      ["ok", `Bool true; "has_more", `Bool false; "messages", `List [profile_only]]) in
  (match Slack_rest_client.parse_channel_messages_response ~status:200 ~body with
   | Ok { messages = [row]; _ } ->
     check (option string) "history keeps the same bot" (Some "B1") row.message.bot_id;
     check (option string) "history keeps its workspace" (Some "T1") row.message.team_id
   | _ -> fail "history lost a bot post");
  let payload = `Assoc
      [ "channel", `String "C1"; "user", `String "U2"; "ts", `String "1700000000.000400"
      ; "thread_ts", `String "   "; "username", `String ""; "parent_user_id", `String "\t"
      ; "bot_id", `String ""; "text", `String "안녕" ] in
  let decode event_type =
    S.decode_event ~bot_user_id:None ~team_id:None ~event_type ~payload in
  (match decode "message" with
   | Ok (S.Message_create m) ->
     check (option string) "no blank thread" None m.thread_ts;
     check (option string) "no blank display name" None m.user_name;
     check (option string) "no blank parent" None m.parent_user_id;
     check (option string) "bot marker is retained" (Some "") m.bot_id
   | Error _ | Ok _ -> fail "message did not decode");
  match decode "app_mention" with
  | Ok (S.App_mention m) ->
    check (option string) "mention has no blank thread" None m.thread_ts
  | Error _ | Ok _ -> fail "mention did not decode"

let test_decode_event_message_missing_fields () =
  (* Missing channel/ts is a schema failure, not Ignored_event. *)
  let payload = `Assoc [ ("type", `String "message"); ("text", `String "x") ] in
  match S.decode_event ~bot_user_id:None ~team_id:None ~event_type:"message" ~payload with
  | Error _ -> ()
  | Ok _ -> fail "message missing channel/ts must be Error"

(* RFC a-keeper-has-its-own-slack-app §3.5: the labelled form names the bot
   too, and a thread reply says who opened the thread. *)
let test_decode_event_message_reads_mentions_and_thread_parent () =
  let message text =
    `Assoc
      [ ("type", `String "message"); ("channel", `String "C1"); ("user", `String "U2")
      ; ("ts", `String "1700000000.000400"); ("thread_ts", `String "1700000000.000100")
      ; ("parent_user_id", `String "U9"); ("text", `String text)
      ]
  in
  let decode text =
    S.decode_event ~bot_user_id:(Some "UBOT") ~team_id:None ~event_type:"message"
      ~payload:(message text)
  in
  (match decode "<@UBOT|keeper> 봐 줘 <@U3> <@UBOT>" with
   | Ok (S.Message_create m) ->
     check bool "labelled bot mention counts" true m.mentions_bot;
     check (list string) "each mentioned id once, in order" [ "UBOT"; "U3" ]
       m.mentioned_user_ids;
     check (option string) "thread opener" (Some "U9") m.parent_user_id
   | Ok _ -> fail "expected Message_create"
   | Error e -> fail e);
  match decode "<@U3|someone> 만" with
  | Ok (S.Message_create m) ->
    check bool "another user's mention is not the bot's" false m.mentions_bot
  | Ok _ -> fail "expected Message_create"
  | Error e -> fail e

(* The payload of docs.slack.dev/reference/events/reaction_added. *)
let decode_reaction item =
  S.decode_event ~bot_user_id:None ~team_id:(Some "T1") ~event_type:"reaction_added"
    ~payload:
      (`Assoc
         [ ("type", `String "reaction_added")
         ; ("user", `String "U1")
         ; ("reaction", `String "thumbsup")
         ; ("item_user", `String "U2")
         ; ("item", `Assoc item)
         ; ("event_ts", `String "2.2")
         ])

let test_decode_event_reaction () =
  (match
     decode_reaction
       [ ("type", `String "message"); ("channel", `String "C1"); ("ts", `String "1.1")
       ; ("channel_type", `String "im") ]
   with
   | Ok (S.Reaction_added r) ->
     check (option string) "who wrote the message" (Some "U2") r.message_author_id;
     check string "when" "2.2" r.event_ts;
     check bool "a direct message" true (r.conversation = Some S.Direct_message)
   | Ok _ -> fail "expected Reaction_added"
   | Error e -> failf "reaction decode error: %s" e);
  (* An error here would leave the event without its ACK. *)
  match decode_reaction [ ("type", `String "file"); ("file", `String "F1") ] with
  | Ok (S.Ignored_event _) -> ()
  | Ok _ | Error _ -> fail "a reaction on a file is ignored"

let test_decode_event_reaction_missing_item_rejected () =
  let payload =
    `Assoc
      [ ("type", `String "reaction_added")
      ; ("user", `String "U1")
      ; ("reaction", `String "thumbsup")
      ]
  in
  match S.decode_event ~bot_user_id:None ~team_id:None ~event_type:"reaction_added" ~payload with
  | Error _ -> ()
  | Ok _ -> fail "reaction_added missing item must be Error"

let test_decode_event_unknown_is_ignored_event () =
  let payload = `Assoc [ ("type", `String "channel_archive") ] in
  match S.decode_event ~bot_user_id:None ~team_id:None ~event_type:"channel_archive" ~payload with
  | Ok (S.Ignored_event (S.Unhandled name)) -> check string "name preserved" "channel_archive" name
  | Ok _ -> fail "unknown event must be Ignored_event, not silent"
  | Error e -> failf "unknown event became Error (should be Ignored): %s" e

(* ---------------------------------------------------------------- *)
(* Direct messages to the agent app (RFC a-slack-app-is-one-keepers-agent) *)
(* ---------------------------------------------------------------- *)

(* The wire shape of a Socket Mode message event, with the fields this gateway
   reads: [channel_type] and [subtype] decide whether it is a direct message
   and whether a person wrote it. *)
let wire_message ?subtype ?thread_ts ?bot_id ~channel_type ~user ~text () =
  let optional key = function None -> [] | Some v -> [ (key, `String v) ] in
  `Assoc
    [ ("type", `String "events_api")
    ; ("envelope_id", `String "EDM")
    ; ( "payload"
      , `Assoc
          [ ("type", `String "event_callback")
          ; ("team_id", `String "T1")
          ; ( "event"
            , `Assoc
                ([ ("type", `String "message")
                 ; ("channel", `String "D1")
                 ; ("channel_type", `String channel_type)
                 ; ("user", `String user)
                 ; ("text", `String text)
                 ; ("ts", `String "1700000000.000700")
                 ]
                 @ optional "subtype" subtype
                 @ optional "thread_ts" thread_ts
                 @ optional "bot_id" bot_id) )
          ] )
    ]

let step_wire ~policy json =
  match S.parse_envelope ~bot_user_id:(Some "UBOT") json with
  | Error e -> failf "wire message did not parse: %s" e
  | Ok env ->
    let t = full_connect_config (cfg ~policy ~bot_user_id:"UBOT" ()) in
    effects_of t (S.Envelope_received env)

let test_direct_message_starts_a_turn_without_a_mention () =
  List.iter
    (fun channel_type ->
       let message ?thread_ts ?bot_id () =
         step_wire ~policy:S.Mention_or_thread
           (wire_message ~channel_type ?thread_ts ?bot_id ~user:"U9" ~text:"오늘 일정 알려줘" ())
       in
       check (list string) (channel_type ^ " reaches the sender gate") [ "emit_event" ]
         (message ());
       check (list string) (channel_type ^ " replies do not require a joined channel thread")
         [ "emit_event" ] (message ~thread_ts:"1700000000.000100" ());
       check (list string) (channel_type ^ " bot replies are ignored") [ "send_ack" ]
         (message ~bot_id:"B1" ()))
    [ "im"; "app_home" ]

let test_channel_message_still_needs_a_mention () =
  let effects =
    step_wire ~policy:S.Mention_or_thread
      (wire_message ~channel_type:"channel" ~user:"U9" ~text:"hi" ())
  in
  check (list string) "a channel message without a mention is ambient"
    [ "emit_ambient" ] effects

(* RFC a-keeper-has-its-own-slack-app §3.5: under Mention_or_thread a person's
   channel thread reply without a mention is the host's call; the other
   policies decide it as before. *)
let test_a_thread_reply_is_left_to_the_host_only_under_mention_or_thread () =
  let reply ?bot_id text =
    wire_message ~channel_type:"channel" ~thread_ts:"1700000000.000100" ?bot_id ~user:"U9"
      ~text ()
  in
  check (list string) "no mention: the host decides" [ "emit_thread_message" ]
    (step_wire ~policy:S.Mention_or_thread (reply "이어서 볼게요"));
  check (list string) "a labelled mention is a turn" [ "emit_event" ]
    (step_wire ~policy:S.Mention_or_thread (reply "<@UBOT|keeper> 이어서"));
  check (list string) "a bot's reply goes on to the host's loop guard" [ "emit_event" ]
    (step_wire ~policy:S.Mention_or_thread (reply ~bot_id:"B1" "봇 글"));
  check (list string) "Mention_only: ambient as before" [ "emit_ambient" ]
    (step_wire ~policy:S.Mention_only (reply "이어서 볼게요"));
  check (list string) "All: a turn as before" [ "emit_event" ]
    (step_wire ~policy:S.All (reply "이어서 볼게요"))

let test_an_edit_is_not_a_message () =
  let json =
    wire_message ~subtype:"message_changed" ~channel_type:"im" ~user:"" ~text:""
      ()
  in
  (match S.parse_envelope ~bot_user_id:None json with
   | Ok { S.event = Some (S.Ignored_event (S.Unhandled name)); _ } ->
     check string "named by its subtype" "message.message_changed" name
   | Ok _ -> fail "an edit must not decode as a new message"
   | Error e -> failf "an edit must not be a parse error: %s" e);
  check (list string) "acked and nothing else" [ "send_ack" ]
    (step_wire ~policy:S.All json)

let test_a_file_share_or_me_line_is_a_message () =
  List.iter
    (fun subtype ->
      check (list string) (subtype ^ " in a DM starts a turn") [ "emit_event" ]
        (step_wire ~policy:S.Mention_or_thread
           (wire_message ~subtype ~channel_type:"im" ~user:"U9"
              ~text:"이 파일 봐 줘" ())))
    [ "file_share"; "me_message" ]

let test_a_message_names_its_workspace () =
  match
    S.parse_envelope ~bot_user_id:None
      (wire_message ~channel_type:"im" ~user:"U9" ~text:"hi" ())
  with
  | Ok { S.event = Some (S.Message_create { conversation; team_id; _ }); _ } ->
    check bool "a direct message" true (conversation = Some S.Direct_message);
    check (option string) "the wrapper's workspace" (Some "T1") team_id
  | Ok _ -> fail "a person's DM decodes as a message"
  | Error e -> failf "DM parse error: %s" e

let test_the_apps_own_dm_reply_starts_nothing () =
  check (list string) "the app's reply is neither a turn nor ambient" [ "send_ack" ]
    (step_wire ~policy:S.Mention_only
       (wire_message ~bot_id:"B1" ~channel_type:"im" ~user:"UBOT"
          ~text:"답장이에요" ()))

(* RFC a-slack-app-is-one-keepers-agent §3.3: the stop button reaches the host
   under every policy, naming its thread, when it was pressed and the
   workspace the wrapper names. The wire shape is the one the test app
   received (§6). *)
let stop_envelope user =
  `Assoc
    [ ("type", `String "events_api")
    ; ("envelope_id", `String "ESTOP")
    ; ( "payload"
      , `Assoc
          [ ("type", `String "event_callback")
          ; ("team_id", `String "T1")
          ; ( "event"
            , `Assoc
                [ ("type", `String "agent_session_stopped")
                ; ("channel", `String "D1")
                ; ("user", user)
                ; ("thread_ts", `String "1700000000.000700")
                ; ("streaming_message_ts", `List [])
                ; ("event_ts", `String "1700000010.000100")
                ] )
          ] )
    ]

let wire_stop = stop_envelope (`String "U9")

let test_the_stop_button_reaches_the_host () =
  (match S.parse_envelope ~bot_user_id:None (stop_envelope `Null) with
   | Ok { S.event = Some (S.Ignored_event _); _ } -> ()
   | Ok _ | Error _ -> fail "a stop without an actor must be acknowledged and ignored");
  (match S.parse_envelope ~bot_user_id:None wire_stop with
   | Ok
       { S.event =
           Some (S.Agent_session_stopped { user_id; channel_id; thread_ts; event_ts; team_id })
       ; _ } ->
     check string "who pressed stop" "U9" user_id;
     check string "the session's channel" "D1" channel_id;
     check string "the session's thread" "1700000000.000700" thread_ts;
     check string "when it was pressed" "1700000010.000100" event_ts;
     check (option string) "the wrapper's workspace" (Some "T1") team_id
   | Ok _ -> fail "a stop decodes as a stop"
   | Error e -> failf "stop parse error: %s" e);
  List.iter
    (fun policy ->
      check (list string)
        ("a stop reaches the host under " ^ S.trigger_policy_to_string policy)
        [ "emit_event" ] (step_wire ~policy wire_stop))
    [ S.Mention_only; S.Mention_or_thread; S.All ]

(* RFC §3.5: a feedback click under a Keeper's answer reaches the host,
   naming the Keeper, the turn and the rating its button carried. Other
   interactive payloads are acknowledged and go no further. The wire shape
   is the one the test app received (#58443). *)
let feedback_turn = Ids.Turn_ref.make ~trace_id:"trace-7" ~absolute_turn:3

let clicked_value rating =
  match Slack_feedback.buttons_block ~keeper_name:"sol" ~turn:feedback_turn with
  | None -> fail "the buttons fit Slack's limit"
  | Some block ->
    let button =
      match rating with
      | Slack_feedback.Good -> "positive_button"
      | Slack_feedback.Bad -> "negative_button"
    in
    Yojson.Safe.Util.(
      block |> member "elements" |> index 0 |> member button |> member "value"
      |> to_string)

let wire_interactive ?(action_id = Slack_feedback.action_id)
    ?(actor = `Assoc [ ("id", `String "U9"); ("team_id", `String "T0HOME") ])
    ~action_type ~value () =
  `Assoc
    [ ("type", `String "interactive")
    ; ("envelope_id", `String "ECLICK")
    ; ( "payload"
      , `Assoc
          [ ("type", `String "block_actions")
          ; ("user", actor)
          ; ("team", `Assoc [ ("id", `String "T1") ])
          ; ( "container"
            , `Assoc
                [ ("type", `String "message")
                ; ("message_ts", `String "1700000020.000100")
                ; ("channel_id", `String "D1")
                ; ("thread_ts", `String "1700000000.000700")
                ] )
          ; ( "actions"
            , `List
                [ `Assoc
                    [ ("type", `String action_type)
                    ; ("action_id", `String action_id)
                    ; ("value", `String value)
                    ] ] )
          ] )
    ]

let test_a_feedback_click_reaches_the_host () =
  List.iter
    (fun rating ->
      let wire =
        wire_interactive ~action_type:"feedback_buttons" ~value:(clicked_value rating) ()
      in
      (match S.parse_envelope ~bot_user_id:None wire with
       | Ok
           { S.event =
               Some (S.Feedback_given { feedback; user_id; user_team_id; channel_id; message_ts; team_id })
           ; _ } ->
         check string "who rated" "U9" user_id;
         check (option string) "the actor's own workspace" (Some "T0HOME") user_team_id;
         check string "the Keeper that answered" "sol" feedback.keeper_name;
         check string "the turn it answered" "trace-7#3"
           (Ids.Turn_ref.to_string feedback.turn);
         check string "the rating"
           (Slack_feedback.rating_label rating)
           (Slack_feedback.rating_label feedback.rating);
         check string "the answer's channel" "D1" channel_id;
         check string "the answer" "1700000020.000100" message_ts;
         check (option string) "the payload's workspace" (Some "T1") team_id
       | Ok _ -> fail "a feedback click decodes as feedback"
       | Error e -> failf "feedback parse error: %s" e);
      check (list string) "feedback is acknowledged before the owner lookup"
        [ "send_ack"; "emit_event" ] (step_wire ~policy:S.Mention_only wire))
    [ Slack_feedback.Good; Slack_feedback.Bad ];
  List.iter (fun actor ->
    check (list string) "no rating without an explicit actor and home team"
      [ "send_ack"; "log" ]
      (step_wire ~policy:S.All
         (wire_interactive ~actor ~action_type:"feedback_buttons"
            ~value:(clicked_value Slack_feedback.Good) ())))
    [ `Null; `Assoc [ "id", `String "U9" ]; `Assoc [ "team_id", `String "T1" ] ];
  check (list string) "another block action is acknowledged only" [ "send_ack"; "log" ]
    (step_wire ~policy:S.All
       (wire_interactive ~action_type:"button" ~value:"anything" ()));
  check (list string) "another app's feedback buttons are acknowledged only"
    [ "send_ack"; "log" ]
    (step_wire ~policy:S.All
       (wire_interactive ~action_id:"probe_feedback" ~action_type:"feedback_buttons"
          ~value:(clicked_value Slack_feedback.Good) ()));
  check (list string) "a value masc did not write is acknowledged only"
    [ "send_ack"; "log" ]
    (step_wire ~policy:S.All
       (wire_interactive ~action_type:"feedback_buttons" ~value:"probe:good" ()))

let test_a_group_dm_still_needs_a_mention () =
  check (list string) "a group DM is answered like a channel" [ "emit_ambient" ]
    (step_wire ~policy:S.Mention_only
       (wire_message ~channel_type:"mpim" ~user:"U9" ~text:"hi" ()))

let test_an_unknown_channel_type_is_not_a_dm () =
  check (list string) "an unnamed conversation kind follows the policy"
    [ "emit_ambient" ]
    (step_wire ~policy:S.Mention_only
       (wire_message ~channel_type:"new_kind" ~user:"U9" ~text:"hi" ()))

(* ---------------------------------------------------------------- *)

(* A reader is told about a phase change, not about a new retry inside one
   (RFC-0480 §3.4). *)
let test_same_phase_ignores_retry_details () =
  let pending reason = S.Reconnect_pending { backoff_until_mono = 1.0; reason } in
  check bool "a new retry reason is the same phase" true
    (S.same_phase (pending "first") (pending "second"));
  check bool "connecting is another phase" false (S.same_phase S.Awaiting_hello S.Connected);
  let refused body = S.Failed (Slack_app.Rejected (Slack_app.Http_status { code = 404; body })) in
  check bool "another failure reason is another phase" false
    (S.same_phase (refused "first") (S.Failed (Slack_app.Identity Slack_app.App_id_mismatch)));
  check bool "another refusal is another phase" false
    (S.same_phase (refused "first") (refused "second"));
  check bool "the same failure is the same phase" true
    (S.same_phase (refused "first") (refused "first"))

(* RFC a-keeper-has-its-own-slack-app §3.3: a Keeper app that did not
   start, or closed, is named in the connector's error, one line each. *)
let test_keeper_app_problems_name_each_keeper () =
  Apps.set_keeper_apps ~folder_problems:[ Apps.Stray_file "Terra.toml" ]
    [ ("tokenless", Apps.Not_starting (Slack_app.Missing_token Slack_app.Bot_token))
    ; ("closing", Apps.Starting { bot_token = "xoxb-closing" })
    ; ("verifying", Apps.Starting { bot_token = "xoxb-verifying" })
    ];
  Apps.set_connection ~keeper_name:"closing"
    (S.Failed (Slack_app.Rejected (Slack_app.Network "down")));
  check (list string) "the folder's problems, then one line for each Keeper app that is not running"
    [ "Slack app file Terra.toml names no Keeper; it is not opened"
    ; "Slack app of closing: closed: refused: network: down"
    ; "Slack app of tokenless: the app file has no bot_token"
    ]
    (Apps.keeper_app_problems ());
  Apps.set_keeper_apps ~folder_problems:[ Apps.Folder_unread "Keeper names unread: disk" ] [];
  check (list string) "an unread folder starts no Keeper app and says so"
    [ "Slack app files unread, so no Keeper app starts: Keeper names unread: disk" ]
    (Apps.keeper_app_problems ());
  Apps.set_keeper_apps ~folder_problems:[] [];
  Apps.set_connection ~keeper_name:"closing" S.Disconnected

let test_decode_agent_view_events_and_context_entities () =
  let payload_context =
    `Assoc
      [ "channel", `String "D123"
      ; "channel_type", `String "im"
      ; "user", `String "U123"
      ; "text", `String "이 채널 요약해줘"
      ; "ts", `String "1710000001.000100"
      ; ( "context"
        , `Assoc
            [ ( "entities"
              , `List
                  [ `Assoc
                      [ "type", `String "slack#/types/channel_id"
                      ; "value", `String "C999"
                      ; "team_id", `String "T123"
                      ]
                  ; `Assoc
                      [ "type", `String "slack#/types/message_context"
                      ; ( "value"
                        , `Assoc
                            [ "channel_id", `String "C999"
                            ; "message_ts", `String "1710000000.000001"
                            ] )
                      ; "team_id", `String "T123"
                      ]
                  ] )
            ] )
      ]
  in
  (match S.decode_event ~bot_user_id:None ~team_id:(Some "T123") ~event_type:"message" ~payload:payload_context with
   | Ok (S.Message_create { context_entities; _ }) ->
     check (list string) "message.im decodes context.entities"
       [ "channel:C999(team:T123)"; "message:C999@1710000000.000001(team:T123)" ]
       (List.map S.format_app_context_entity context_entities)
   | Ok _ | Error _ -> fail "expected Message_create with context_entities");
  let payload_app_context =
    `Assoc
      [ "type", `String "app_context_changed"
      ; ( "app_context"
        , `Assoc
            [ ( "entities"
              , `List
                  [ `Assoc
                      [ "type", `String "slack#/types/channel_id"
                      ; "value", `String "C777"
                      ]
                  ] )
            ] )
      ]
  in
  (match S.decode_event ~bot_user_id:None ~team_id:(Some "T123") ~event_type:"app_context_changed" ~payload:payload_app_context with
   | Ok (S.App_context_changed { context_entities; _ }) ->
     check (list string) "app_context_changed decodes app_context fallback"
       [ "channel:C777" ]
       (List.map S.format_app_context_entity context_entities)
   | Ok _ | Error _ -> fail "expected App_context_changed");
  let payload_home =
    `Assoc
      [ "channel", `String "D123"
      ; "user", `String "U123"
      ; "tab", `String "messages"
      ]
  in
  (match S.decode_event ~bot_user_id:None ~team_id:(Some "T123") ~event_type:"app_home_opened" ~payload:payload_home with
   | Ok (S.App_home_opened { channel_id = "D123"; user_id = "U123"; tab = "messages"; _ }) -> ()
   | Ok _ | Error _ -> fail "expected App_home_opened");
  (match S.decode_event ~bot_user_id:None ~team_id:(Some "T123") ~event_type:"app_home_opened"
           ~payload:(`Assoc [ "channel", `String " "; "user", `String "U123" ]) with
   | Error _ -> ()
   | Ok _ -> fail "blank channel in app_home_opened must be rejected");
  let payload_title =
    `Assoc
      [ "channel", `String "D123"
      ; "thread_ts", `String "1710000001.000100"
      ; "title", `String "배포 점검"
      ]
  in
  (match S.decode_event ~bot_user_id:None ~team_id:(Some "T123") ~event_type:"agent_session_title_changed" ~payload:payload_title with
   | Ok (S.Agent_session_title_changed { channel_id = "D123"; thread_ts = "1710000001.000100"; title = "배포 점검"; _ }) -> ()
   | Ok _ | Error _ -> fail "expected Agent_session_title_changed");
  match S.decode_event ~bot_user_id:None ~team_id:(Some "T123") ~event_type:"agent_session_title_changed"
          ~payload:(`Assoc [ "channel", `String "D123"; "thread_ts", `String "" ]) with
  | Error _ -> ()
  | Ok _ -> fail "blank thread_ts in agent_session_title_changed must be rejected"

let test_decode_app_context_changed_user_id () =
  let event_fields ?user () =
    let user_field =
      match user with None -> [] | Some uid -> [ "user", `String uid ]
    in
    `Assoc
      ([ "type", `String "app_context_changed"
       ; ( "app_context"
         , `Assoc
             [ ( "entities"
               , `List
                   [ `Assoc
                       [ "type", `String "slack#/types/channel_id"
                       ; "value", `String "C777"
                       ]
                   ] )
             ] )
       ]
       @ user_field)
  in
  let envelope ?user ?authorizations () =
    let auth_field =
      match authorizations with None -> [] | Some entries -> [ "authorizations", `List entries ]
    in
    `Assoc
      [ "type", `String "events_api"
      ; "envelope_id", `String "ECTX"
      ; ( "payload"
        , `Assoc
            ([ "type", `String "event_callback"
             ; "team_id", `String "T123"
             ; "event", event_fields ?user ()
             ]
             @ auth_field) )
      ]
  in
  let parsed_user ~bot_user_id json =
    match S.parse_envelope ~bot_user_id json with
    | Ok { S.event = Some (S.App_context_changed { user_id; context_entities; _ }); _ } ->
      check (list string) "entity preserved" [ "channel:C777" ]
        (List.map S.format_app_context_entity context_entities);
      user_id
    | Ok _ -> fail "expected App_context_changed envelope"
    | Error detail -> fail detail
  in
  check (option string) "explicit event.user decoded" (Some "U123")
    (parsed_user ~bot_user_id:(Some "UBOT")
       (envelope ~user:"U123"
          ~authorizations:[ `Assoc [ "user_id", `String "U999"; "is_bot", `Bool false ] ]
          ()));
  check (option string) "an installing human does not identify the viewer" None
    (parsed_user ~bot_user_id:(Some "UBOT")
       (envelope
          ~authorizations:[ `Assoc [ "user_id", `String "U777"; "is_bot", `Bool false ] ]
          ()));
  check (option string) "a bot installation does not identify the viewer" None
    (parsed_user ~bot_user_id:(Some "UBOT")
       (envelope
          ~authorizations:[ `Assoc [ "user_id", `String "UBOT"; "is_bot", `Bool true ] ]
          ()));
  check (option string) "authorization matching bot_user_id is ignored" None
    (parsed_user ~bot_user_id:(Some "UBOT")
       (envelope
          ~authorizations:[ `Assoc [ "user_id", `String "UBOT" ] ]
          ()));
  check (option string) "omitted user and authorizations stays None" None
    (parsed_user ~bot_user_id:None (envelope ()))

let test_context_cache_exact_account () =
  let cache = Slack_context_cache.create ~max_entries:16 () in
  let ch id = S.Channel_context { channel_id = id; team_id = Some "T1" } in
  let fmt entities = List.map S.format_app_context_entity entities in
  check (list string) "empty cache returns []" []
    (fmt (Slack_context_cache.lookup cache ~keeper_name:"sol" ~team_id:(Some "T1") ~user_id:"U1"));
  Slack_context_cache.update cache ~keeper_name:"sol" ~team_id:(Some "T1") ~user_id:" " [ ch "C0" ];
  Slack_context_cache.update cache ~keeper_name:"sol" ~team_id:None ~user_id:"U1" [ ch "C0" ];
  check int "unidentified viewers get no entry" 0 (Slack_context_cache.length cache);
  Slack_context_cache.update cache ~keeper_name:"sol" ~team_id:(Some "T1") ~user_id:"U1" [ ch "C_U1" ];
  check (list string) "exact account" [ "channel:C_U1(team:T1)" ]
    (fmt (Slack_context_cache.lookup cache ~keeper_name:"sol" ~team_id:(Some "T1") ~user_id:"U1"));
  check (list string) "another user has no context" []
    (fmt (Slack_context_cache.lookup cache ~keeper_name:"sol" ~team_id:(Some "T1") ~user_id:"U2"));
  check (list string) "another Keeper's app does not share entries" []
    (fmt (Slack_context_cache.lookup cache ~keeper_name:"terra" ~team_id:(Some "T1") ~user_id:"U1"));
  check (list string) "other team does not share entries" []
    (fmt (Slack_context_cache.lookup cache ~keeper_name:"sol" ~team_id:(Some "T2") ~user_id:"U1"));
  Slack_context_cache.update cache ~keeper_name:"sol" ~team_id:(Some "T1") ~user_id:"U2" [ ch "C_U2" ];
  Slack_context_cache.update cache ~keeper_name:"sol" ~team_id:(Some "T1") ~user_id:"U1" [];
  check int "clearing user slot removes it" 1 (Slack_context_cache.length cache);
  check (list string) "cleared user has no context" []
    (fmt (Slack_context_cache.lookup cache ~keeper_name:"sol" ~team_id:(Some "T1") ~user_id:"U1"));
  check (list string) "another account keeps its own context" [ "channel:C_U2(team:T1)" ]
    (fmt (Slack_context_cache.lookup cache ~keeper_name:"sol" ~team_id:(Some "T1") ~user_id:"U2"))

let test_context_cache_lru_eviction_and_bounds () =
  let check_invalid max_entries =
    match Slack_context_cache.create ~max_entries () with
    | _ -> failf "max_entries=%d must raise Invalid_argument" max_entries
    | exception Invalid_argument _ -> ()
  in
  check_invalid 0;
  check_invalid (-5);
  let cache = Slack_context_cache.create ~max_entries:2 () in
  check int "configured bound" 2 (Slack_context_cache.max_entries cache);
  let ch id = S.Channel_context { channel_id = id; team_id = None } in
  let fmt entities = List.map S.format_app_context_entity entities in
  let keeper_name = "sol" in
  Slack_context_cache.update cache ~keeper_name ~team_id:(Some "T1") ~user_id:"U1" [ ch "C1" ];
  Slack_context_cache.update cache ~keeper_name ~team_id:(Some "T1") ~user_id:"U2" [ ch "C2" ];
  check int "at capacity" 2 (Slack_context_cache.length cache);
  (* Looking up U1 refreshes its recency, so U2 is evicted when U3 enters. *)
  check (list string) "lookup refreshes U1" [ "channel:C1" ]
    (fmt (Slack_context_cache.lookup cache ~keeper_name ~team_id:(Some "T1") ~user_id:"U1"));
  Slack_context_cache.update cache ~keeper_name ~team_id:(Some "T1") ~user_id:"U3" [ ch "C3" ];
  check int "eviction keeps length bounded" 2 (Slack_context_cache.length cache);
  check (list string) "U2 evicted as LRU" []
    (fmt (Slack_context_cache.lookup cache ~keeper_name ~team_id:(Some "T1") ~user_id:"U2"));
  check (list string) "U1 retained" [ "channel:C1" ]
    (fmt (Slack_context_cache.lookup cache ~keeper_name ~team_id:(Some "T1") ~user_id:"U1"));
  check (list string) "U3 retained" [ "channel:C3" ]
    (fmt (Slack_context_cache.lookup cache ~keeper_name ~team_id:(Some "T1") ~user_id:"U3"));
  Slack_context_cache.clear cache;
  check int "clear empties cache" 0 (Slack_context_cache.length cache);
  check (list string) "cleared cache returns []" []
    (fmt (Slack_context_cache.lookup cache ~keeper_name ~team_id:(Some "T1") ~user_id:"U1"))

let test_slack_tool_approval_codec_and_blocks () =
  let module A = Slack_tool_approval in
  check string "approve wire" "approve" (A.decision_to_string A.Approve);
  check string "deny wire" "deny" (A.decision_to_string A.Deny);
  check bool "decision_of_string approve" true
    (A.decision_of_string "approve" = Some A.Approve);
  check bool "decision_of_string deny" true
    (A.decision_of_string "deny" = Some A.Deny);
  check bool "decision_of_string rejects unknown" true
    (A.decision_of_string "yes" = None && A.decision_of_string "APPROVE" = None);
  check bool "distinct button action_ids" true
    (not (String.equal A.approve_action_id A.deny_action_id));
  check bool "classify approve action_id" true
    (A.button_kind_of_action_id A.approve_action_id = Some A.Approve_button);
  check bool "classify deny action_id" true
    (A.button_kind_of_action_id A.deny_action_id = Some A.Deny_button);
  check bool "reject unknown action_id" true
    (A.button_kind_of_action_id "masc_tool_approval_other" = None);
  let blocks =
    match
      A.prompt_blocks ~keeper_name:"sol" ~approval_id:"ap-1"
        ~tool_call_name:"keeper_shell"
        ~args:{|{"cmd":"deploy","api_key":"sk-live-secret1234567890","note":"```inject``` <@UALL>"}|}
        ~question:"Run deploy command?"
        ~because:"shell mutation policy"
    with
    | Some bs -> bs
    | None -> fail "expected prompt blocks"
  in
  check int "section + actions" 2 (List.length blocks);
  let section_json = List.nth blocks 0 in
  let actions_json = List.nth blocks 1 in
  let section_text =
    Yojson.Safe.Util.(section_json |> member "text" |> member "text" |> to_string)
  in
  let has needle =
    let nlen = String.length needle and hlen = String.length section_text in
    let rec scan i =
      if i + nlen > hlen then false
      else if String.sub section_text i nlen = needle then true
      else scan (i + 1)
    in
    scan 0
  in
  check bool "tool name rendered" true (has "keeper_shell");
  check bool "secret api_key value redacted" false (has "sk-live-secret1234567890");
  check bool "raw mention escaped" false (has "<@UALL>");
  check bool "embedded fence escaped" false (has "```inject```");
  let elements = Yojson.Safe.Util.(actions_json |> member "elements" |> to_list) in
  check int "two buttons" 2 (List.length elements);
  let approve_btn = List.nth elements 0 in
  let deny_btn = List.nth elements 1 in
  check string "approve action_id" A.approve_action_id
    Yojson.Safe.Util.(approve_btn |> member "action_id" |> to_string);
  check string "approve style" "primary"
    Yojson.Safe.Util.(approve_btn |> member "style" |> to_string);
  check string "deny action_id" A.deny_action_id
    Yojson.Safe.Util.(deny_btn |> member "action_id" |> to_string);
  check string "deny style" "danger"
    Yojson.Safe.Util.(deny_btn |> member "style" |> to_string);
  let approve_val = Yojson.Safe.Util.(approve_btn |> member "value" |> to_string) in
  let deny_val = Yojson.Safe.Util.(deny_btn |> member "value" |> to_string) in
  (match A.of_value approve_val with
   | Ok { keeper_name = "sol"; approval_id = "ap-1"; decision = A.Approve } -> ()
   | Ok _ | Error _ -> fail "approve value round-trip failed");
  (match A.of_value deny_val with
   | Ok { keeper_name = "sol"; approval_id = "ap-1"; decision = A.Deny } -> ()
   | Ok _ | Error _ -> fail "deny value round-trip failed");
  (* Strict value parser rejects malformed / extra / duplicate / empty fields. *)
  List.iter
    (fun bad ->
       match A.of_value bad with
       | Error _ -> ()
       | Ok _ -> failf "expected strict rejection for %S" bad)
    [ "not-json"
    ; "[]"
    ; {|{"keeper":"sol","approval_id":"ap-1","decision":"maybe"}|}
    ; {|{"keeper":"","approval_id":"ap-1","decision":"approve"}|}
    ; {|{"keeper":"sol","approval_id":"  ","decision":"approve"}|}
    ; {|{"keeper":"sol","approval_id":"ap-1","decision":"approve","extra":"1"}|}
    ; {|{"keeper":"sol","keeper":"luna","approval_id":"ap-1","decision":"approve"}|}
    ; {|{"keeper":"sol","decision":"approve"}|}
    ];
  (* Oversized value past 2,000 bytes returns None. *)
  check bool "oversized approval_id rejected" true
    (Option.is_none
       (A.prompt_blocks ~keeper_name:"sol"
          ~approval_id:(String.make 2001 'x')
          ~tool_call_name:"t" ~args:"{}" ~question:"q" ~because:"b"));
  (* Settled blocks remove actions and safely render actor. *)
  let settled_mention =
    A.settled_blocks ~tool_call_name:"keeper_shell" ~outcome_label:"승인됨"
      ~actor:(Some "U09L0RHPW7P")
  in
  check int "settled is one section block" 1 (List.length settled_mention);
  let settled_wire = Yojson.Safe.to_string (`List settled_mention) in
  check bool "settled has no actions block" false
    (String.contains settled_wire 'a'
     &&
     let needle = "\"actions\"" in
     let nlen = String.length needle and hlen = String.length settled_wire in
     let rec scan i =
       if i + nlen > hlen then false
       else if String.sub settled_wire i nlen = needle then true
       else scan (i + 1)
     in
     scan 0);
  check bool "valid Slack user id rendered as mention" true
    (let needle = "<@U09L0RHPW7P>" in
     let nlen = String.length needle and hlen = String.length settled_wire in
     let rec scan i =
       if i + nlen > hlen then false
       else if String.sub settled_wire i nlen = needle then true
       else scan (i + 1)
     in
     scan 0);
  let settled_inject =
    A.settled_blocks ~tool_call_name:"keeper_shell" ~outcome_label:"거절됨"
      ~actor:(Some "<!channel>")
    |> fun bs -> Yojson.Safe.to_string (`List bs)
  in
  check bool "channel mention injection is escaped" true
    (let needle = "&lt;!channel&gt;" in
     let nlen = String.length needle and hlen = String.length settled_inject in
     let rec scan i =
       if i + nlen > hlen then false
       else if String.sub settled_inject i nlen = needle then true
       else scan (i + 1)
     in
     scan 0);
  (* Five or six consecutive backticks in args must never leave a literal
     triple-backtick inside the fenced preview body. *)
  (match
     A.prompt_blocks ~keeper_name:"sol" ~approval_id:"ap-ticks"
       ~tool_call_name:"keeper_shell"
       ~args:"before ````` mid `````` after"
       ~question:"Allow?" ~because:"policy"
   with
   | None -> fail "expected prompt blocks for multi-backtick args"
   | Some (section :: _) ->
     let text =
       Yojson.Safe.Util.(section |> member "text" |> member "text" |> to_string)
     in
     let open_fence = "```\n" and close_fence = "\n```" in
     let find_from needle start =
       let nlen = String.length needle and hlen = String.length text in
       let rec scan i =
         if i + nlen > hlen then None
         else if String.sub text i nlen = needle then Some i
         else scan (i + 1)
       in
       scan start
     in
     (match find_from open_fence 0 with
      | None -> fail "expected fenced args block"
      | Some open_idx ->
        let body_start = open_idx + String.length open_fence in
        (match find_from close_fence body_start with
         | None -> fail "expected closing fence"
         | Some close_idx ->
           let body = String.sub text body_start (close_idx - body_start) in
           let has_triple =
             let blen = String.length body in
             let rec scan i =
               if i + 3 > blen then false
               else if String.sub body i 3 = "```" then true
               else scan (i + 1)
             in
             scan 0
           in
           check bool "5+ backticks never leave triple-backtick inside fence"
             false has_triple))
   | Some [] -> fail "expected non-empty prompt blocks");
  (* Only a registered owner can approve, and only on an Operator Keeper. *)
  (match A.authorize_actor ~presser:A.Linked_and_allowed
      ~operator_keeper_authorized:true ~clicking_user_id:" " with
   | A.Unauthorized A.No_clicking_user -> ()
   | A.Unauthorized _ | A.Authorized -> fail "missing user id");
  check bool "a linked presser who may change the Keeper" true
    (A.authorize_actor ~presser:A.Linked_and_allowed
       ~operator_keeper_authorized:true ~clicking_user_id:"U_ADMIN"
     = A.Authorized);
  (match
     A.authorize_actor ~presser:(A.Not_allowed "not linked")
       ~operator_keeper_authorized:true ~clicking_user_id:"U_OP"
   with
   | A.Unauthorized _ -> ()
   | A.Authorized -> fail "a presser the link refuses must not be admitted");
  (match
     A.authorize_actor ~presser:A.Linked_and_allowed
       ~operator_keeper_authorized:false ~clicking_user_id:"U_ADMIN"
   with
   | A.Unauthorized A.Not_an_operator_keeper -> ()
   | A.Unauthorized _ -> fail "a Person Keeper refusal must name the Keeper"
   | A.Authorized -> fail "a linked presser must not approve a Person Keeper")

let test_tool_approval_interactive_decode_and_routing () =
  let module A = Slack_tool_approval in
  let button_value decision =
    match
      A.prompt_blocks ~keeper_name:"sol" ~approval_id:"ap-99"
        ~tool_call_name:"keeper_shell" ~args:"{}" ~question:"q" ~because:"b"
    with
    | None -> fail "expected prompt blocks"
    | Some blocks ->
      let idx = match decision with A.Approve -> 0 | A.Deny -> 1 in
      Yojson.Safe.Util.(
        List.nth blocks 1 |> member "elements" |> index idx |> member "value"
        |> to_string)
  in
  List.iter
    (fun (decision, action_id) ->
       let wire =
         wire_interactive ~action_id ~action_type:"button"
           ~value:(button_value decision) ()
       in
       (match S.parse_envelope ~bot_user_id:None wire with
        | Ok
            { S.event =
                Some
                  (S.Tool_approval_action
                     { channel_id = "D1"
                     ; message_ts = "1700000020.000100"
                     ; thread_ts = Some "1700000000.000700"
                     ; user_id = "U9"
                     ; keeper_name = "sol"
                     ; approval_id = "ap-99"
                     ; decision = got_decision
                     ; team_id = Some "T1"
                     ; user_team_id = Some "T0HOME"
                     })
            ; _ } ->
          check string "decision decoded"
            (A.decision_to_string decision)
            (A.decision_to_string got_decision)
        | Ok _ -> fail "expected Tool_approval_action"
        | Error e -> failf "unexpected parse error: %s" e);
       check (list string) "approval click reaches host under any policy"
         [ "emit_event" ]
         (step_wire ~policy:S.Mention_only wire))
    [ A.Approve, A.approve_action_id; A.Deny, A.deny_action_id ];
  (* thread_ts falls back to payload.message.thread_ts when container omits it. *)
  let payload_msg_thread =
    `Assoc
      [ "type", `String "block_actions"
      ; "user", `Assoc [ "id", `String "U9" ]
      ; "team", `Assoc [ "id", `String "T1" ]
      ; ( "container"
        , `Assoc
            [ "type", `String "message"
            ; "message_ts", `String "1700000020.000100"
            ; "channel_id", `String "C1"
            ] )
      ; "message", `Assoc [ "thread_ts", `String "1700000000.000500" ]
      ; ( "actions"
        , `List
            [ `Assoc
                [ "type", `String "button"
                ; "action_id", `String A.approve_action_id
                ; "value", `String (button_value A.Approve)
                ]
            ] )
      ]
  in
  (match S.decode_interactive payload_msg_thread with
   | S.Tool_approval_action { thread_ts = Some "1700000000.000500"; _ } -> ()
   | S.Question_submitted _ | S.Tool_approval_action _ | S.Message_create _ | S.App_mention _
   | S.Reaction_added _ | S.Agent_session_stopped _ | S.Feedback_given _
   | S.App_home_opened _ | S.App_context_changed _
   | S.Agent_session_title_changed _ | S.Ignored_event _ ->
     fail "expected thread_ts fallback from payload.message");
  (* Mismatched action_id vs decision is rejected as Ignored_event. *)
  let mismatched =
    wire_interactive ~action_id:A.approve_action_id ~action_type:"button"
      ~value:(button_value A.Deny) ()
  in
  check (list string) "mismatched action_id/decision is ACKed and ignored"
    [ "send_ack"; "log" ] (step_wire ~policy:S.All mismatched);
  (* Malformed value is ACKed and ignored. *)
  let bad_value =
    wire_interactive ~action_id:A.approve_action_id ~action_type:"button"
      ~value:"{not-json" ()
  in
  check (list string) "malformed value is ACKed and ignored"
    [ "send_ack"; "log" ] (step_wire ~policy:S.All bad_value);
  (* Missing user.id is ACKed and ignored. *)
  let no_user =
    `Assoc
      [ "type", `String "block_actions"
      ; ( "container"
        , `Assoc
            [ "type", `String "message"
            ; "message_ts", `String "1700000020.000100"
            ; "channel_id", `String "C1"
            ] )
      ; ( "actions"
        , `List
            [ `Assoc
                [ "type", `String "button"
                ; "action_id", `String A.approve_action_id
                ; "value", `String (button_value A.Approve)
                ]
            ] )
      ]
  in
  match S.decode_interactive no_user with
  | S.Ignored_event _ -> ()
  | S.Message_create _ | S.App_mention _ | S.Reaction_added _
  | S.Agent_session_stopped _ | S.Feedback_given _ | S.Question_submitted _ | S.Tool_approval_action _
  | S.App_home_opened _ | S.App_context_changed _
  | S.Agent_session_title_changed _ ->
    fail "missing user object must decode as Ignored_event"

let controls ~multiple labels =
  match Slack_ask_choice.blocks ~ask_id:"ask1" ~body:"배포할까요?" ~multiple ~labels with
  | Some [ section; (`Assoc row as actions) ] ->
    let block_id = List.assoc "block_id" row in
    let items = Yojson.Safe.Util.to_list (List.assoc "elements" row) in
    let payload ?(state = `Null) action =
      let action = `Assoc (("block_id", block_id) :: Yojson.Safe.Util.to_assoc action) in
      `Assoc [ "type", `String "block_actions"
             ; "team", `Assoc [ "id", `String "T1" ]
             ; "user", `Assoc [ "id", `String "U1"; "team_id", `String "T2" ]
             ; "container", `Assoc [ "type", `String "message"; "channel_id", `String "C1"
                                   ; "message_ts", `String "1000.2" ]
             ; "message", `Assoc [ "user", `String "UBOT"; "ts", `String "1000.2"
                                 ; "blocks", `List [ section; actions ] ]
             ; "actions", `List [ action ]; "state", state ]
    in
    block_id, items, payload
  | _ -> fail "the complete question must be representable"

let question_press payload =
  match S.decode_interactive payload with
  | S.Question_submitted press -> press
  | _ -> fail "missing submission"

let check_ack_only payload =
  let event = S.decode_interactive payload in
  let env = S.{ kind = Interactive_env; envelope_id = Some "E1"; event = Some event } in
  let _, effects = S.step (full_connect ()) ~now_mono:0. (S.Envelope_received env) in
  match List.filter (function S.Log _ -> false | _ -> true) effects with
  | [ S.Send_ack { envelope_id = "E1" } ] -> ()
  | _ -> fail "a menu edit must be acknowledged without sending a submission"

let test_one_question_receipt () =
  let labels = [ "yes"; "no" ] in
  let _, buttons, send = controls ~multiple:false labels in
  let payload = send (List.nth buttons 1) in
  let press = question_press payload in
  check string "actor's workspace" "T2" press.user_team_id;
  check bool "choice and label agree" true (Slack_ask_choice.matches press ~multiple:false ~labels);
  check bool "a renamed choice cannot be submitted" false
    (Slack_ask_choice.matches press ~multiple:false ~labels:[ "yes"; "cancel" ]);
  let env = S.{ kind = Interactive_env; envelope_id = Some "E1"; event = Some (Question_submitted press) } in
  match S.step (full_connect ()) ~now_mono:0. (S.Envelope_received env) with
  | _, [ Send_ack { envelope_id = "E1" }; Emit_event { envelope_id = None; event = Question_submitted _ } ] -> ()
  | _ -> fail "exactly one receipt before queue admission"

let test_multiple_selection_requires_submit () =
  let open Yojson.Safe.Util in
  let labels = [ "가"; "나"; "다" ] in
  let id, items, send = controls ~multiple:true labels in
  let menu, submit = match items with [ m; s ] -> m, s | _ -> fail "expected menu with submit" in
  let opts = menu |> member "options" |> to_list in
  let first, last = List.hd opts, List.nth opts 2 in
  let submit_selection selected =
    let values = `Assoc [ to_string id, `Assoc [ to_string (member "action_id" menu),
      `Assoc [ "type", member "type" menu; "selected_options", `List selected ] ] ] in
    send ~state:(`Assoc [ "values", values ]) submit
  in
  check_ack_only (send menu);
  let empty = question_press (submit_selection []) in
  check bool "explicit empty submit needs a private refusal" false
    (Slack_ask_choice.matches empty ~multiple:true ~labels);
  let press = question_press (submit_selection [ first; last ]) in
  check bool "complete selection" true (Slack_ask_choice.matches press ~multiple:true ~labels);
  check (list int) "positions" [ 1; 3 ]
    (List.map (fun (c : Connector_choice.selection) -> c.position) press.selection);
  check bool "duplicate selection" false
    (Slack_ask_choice.matches (question_press (submit_selection [ last; last ])) ~multiple:true ~labels);
  check bool "the submit button is reserved at any depth" true
    (Option.is_some (Slack_ask_choice.first_action_id (`Assoc [ "accessory", submit ])))

let test_large_single_question () =
  let open Yojson.Safe.Util in
  let labels = List.init 100 (fun i -> string_of_int (i + 1)) in
  let _, items, send = controls ~multiple:false labels in
  let menu = List.hd items in
  let select value = send (`Assoc (("selected_option", value) :: to_assoc menu)) in
  let press = question_press (select (List.nth (to_list (member "options" menu)) 99)) in
  check bool "one from a menu" true (Slack_ask_choice.matches press ~multiple:false ~labels);
  check_ack_only (select `Null);
  List.iter (fun labels ->
    check bool "offer the whole question or none" true
      (Option.is_none (Slack_ask_choice.blocks ~ask_id:"a" ~body:"question" ~multiple:false ~labels)))
    [ "101" :: labels; [ "A"; "A" ]; [ String.make 76 'x' ]; [] ]

let test_block_content_never_dispatches_an_action () =
  let raw = {|{"channel":"C1","ts":"12.01","text":"요약","user":"U1","blocks":[
    {"type":"data_table","caption":"합계 <@UBOT>","rows":[
      [{"type":"raw_text","text":"도시"},{"type":"raw_text","text":"수량"}],
      [{"type":"raw_text","text":"A|B"},{"type":"raw_number","text":"3,000","value":3000}]]},
    {"type":"actions","elements":[{"type":"button","text":{"type":"plain_text","text":"선택"},
     "action_id":"private-action","value":"internal-value"}]}]}|} in
  let payload = Yojson.Safe.from_string raw in
  let expected = "합계 <@UBOT>\n\n| 도시 | 수량 |\n| --- | --- |\n| A\\|B | 3,000 |" in
  let project text blocks =
    check string "authored text for the sender gate" "요약" text;
    match Slack_block_text.shown ~render:Fun.id ~text blocks with
    | [table] -> table
    | _ -> fail "expected only a table" in
  let decode event_type =
    match S.decode_event ~bot_user_id:(Some "UBOT") ~team_id:None ~event_type ~payload with
    | Ok (S.Message_create m) ->
      check bool "a caption cannot trigger a mention" false m.mentions_bot;
      check (list string) "no user addresses in a figure" [] m.mentioned_user_ids;
      project m.text m.blocks
    | Ok (S.App_mention m) -> project m.text m.blocks
    | _ -> fail "the message lost its route"
  in
  check string "message body" expected (decode "message");
  check string "mention body" expected (decode "app_mention");
  let body = {|{"ok":true,"has_more":false,"messages":[|} ^ raw ^ "]}" in
  (match Slack_rest_client.parse_channel_messages_response ~status:200 ~body with
   | Ok { messages = [row]; _ } ->
     check string "history agrees" expected (project row.message.text row.message.blocks)
   | Error error -> failf "history: %a" Slack_rest_client.pp_error error
   | Ok _ -> fail "missing history row");
  let button = Yojson.Safe.from_string
    {|{"blocks":[{"type":"actions","elements":[{"type":"button","value":"v","text":{"type":"plain_text","text":"activate"}}]}]}|} in
  check (list string) "a button label is not a message" []
    Slack_block_text.(shown ~render:Fun.id ~text:"" (of_message button))
;;

(* ---------------------------------------------------------------- *)
(* Slack_socket_client lifecycle (hello timeout + terminal Failed)   *)
(* ---------------------------------------------------------------- *)

type slack_socket =
  { incoming : Wss_connection.inbound Eio.Stream.t
  ; closed : unit Eio.Promise.t
  ; close : unit -> unit
  ; spawn : (unit -> unit) -> unit
  }

let fake_slack_transport () =
  let connections = Eio.Stream.create 4 in
  let transport : slack_socket Gateway_socket.transport =
    { connect = (fun ~sw ~url:_ ->
        let closed, close = Eio.Promise.create () in
        let socket =
          { incoming = Eio.Stream.create 16
          ; closed
          ; close = (fun () -> Eio.Promise.resolve close ())
          ; spawn = Eio.Fiber.fork ~sw
          }
        in
        Eio.Stream.add connections socket;
        socket)
    ; read = (fun socket ->
        Eio.Fiber.first
          (fun () -> Eio.Stream.take socket.incoming)
          (fun () -> Eio.Promise.await socket.closed; raise End_of_file))
    ; send_text = (fun _ _ -> ())
    ; close = (fun socket -> socket.close ())
    ; spawn = (fun socket f -> socket.spawn f)
    }
  in
  transport, (fun () -> Eio.Stream.take connections)

let test_invalid_bot_is_acknowledged_before_reporting () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let transport, connect = fake_slack_transport () in
  let acks = ref [] and reports = ref [] and admitted = ref [] in
  let finished, finish = Eio.Promise.create () in
  let send_text _ body =
    let id = Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "envelope_id" |> to_string) in
    acks := id :: !acks;
    if String.equal id "valid" then Eio.Promise.resolve finish ()
  in
  let on_invalid_bot_identity (coords : S.message_coordinates option) =
    let address = Option.map (fun (m : S.message_coordinates) -> m.channel_id, m.ts) coords in
    reports := (List.hd !acks, address) :: !reports
  in
  let accept event =
    admitted := event :: !admitted;
    Ok S.Durable_accepted
  in
  let run () =
    Slack_socket_client.For_testing.run_with_transport ~transport:{ transport with send_text }
      ~fetch_url:(fun () -> Ok "wss://slack.example/bot")
      ~claim_hello:(fun ~app_id:_ -> Ok ()) ~closed_by_other:(fun () -> None)
      ~on_connection_state:ignore ~sw ~env ~bot_user_id:(Some "UBOT")
      ~reconnect_waits:(waits ~first:0.02 ~max:0.05)
      ~trigger_policy:(fun () -> S.All) ~on_invalid_bot_identity
      ~on_event:accept ~on_ambient:accept ~on_thread_message:accept ()
  in
  let send () =
    let socket = connect () in
    let write body = Eio.Stream.add socket.incoming (Wss_connection.Message body) in
    write {|{"type":"hello","connection_info":{"app_id":"A1"}}|};
    let post id event =
      write (Printf.sprintf
        {|{"type":"events_api","envelope_id":"%s","payload":{"type":"event_callback","event":%s}}|}
        id event)
    in
    post "conflict"
      {|{"type":"app_mention","channel":"C1","ts":"1.1","thread_ts":"1.0","user":"U1","bot_id":"B1","bot_profile":{"id":"B2"}}|};
    post "ambiguous"
      {|{"type":"message","channel":"C2","ts":"2.1","ts":"2.2","user":"U1","bot_id":null}|};
    post "unrelated" {|{"type":"invalid message bot identity"}|};
    post "valid" {|{"type":"app_mention","channel":"C1","ts":"3.0","user":"U3"}|};
    Eio.Promise.await finished
  in
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () -> Eio.Fiber.first run send);
  check (list string) "one ACK per envelope" ["conflict"; "ambiguous"; "unrelated"; "valid"]
    (List.rev !acks);
  check (list (pair string (option (pair string string)))) "report the unique message after its ACK"
    ["conflict", Some ("C1", "1.1"); "ambiguous", None] (List.rev !reports);
  match !admitted with
  | [S.App_mention { user_id = "U3"; _ }] -> ()
  | _ -> fail "refusals and unrelated events must never reach host admission"

let test_slack_client_hello_timeout_closes_and_reconnects () =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let transport, connect = fake_slack_transport () in
      let fetch_count = ref 0 in
      let fetch_url () =
        incr fetch_count;
        Ok (Printf.sprintf "wss://slack.example/%d" !fetch_count)
      in
      let connected_p, resolve_connected = Eio.Promise.create () in
      let resolved = Atomic.make false in
      let on_connection_state = function
        | S.Connected ->
          if Atomic.compare_and_set resolved false true then
            Eio.Promise.resolve resolve_connected ()
        | S.Disconnected | S.Awaiting_hello | S.Reconnect_pending _ | S.Failed _ -> ()
      in
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
        Eio.Fiber.first
          (fun () ->
            Slack_socket_client.For_testing.run_with_transport ~on_invalid_bot_identity:ignore
              ~hello_timeout_s:0.05 ~transport ~fetch_url
              ~claim_hello:(fun ~app_id:_ -> Ok ())
              ~closed_by_other:(fun () -> None)
              ~on_connection_state ~sw ~env ~bot_user_id:(Some "UBOT")
              ~reconnect_waits:(waits ~first:0.02 ~max:0.05)
              ~trigger_policy:(fun () -> S.Mention_only)
              ~on_event:(fun _ -> Ok S.Durable_accepted)
              ~on_ambient:(fun _ -> Ok S.Durable_accepted)
              ~on_thread_message:(fun _ -> Ok S.Durable_accepted)
              ())
          (fun () ->
            let silent = connect () in
            (* Malformed and non-hello frames in Awaiting_hello must not clear
               the hello deadline. *)
            Eio.Stream.add silent.incoming
              (Wss_connection.Message "{not json");
            Eio.Stream.add silent.incoming
              (Wss_connection.Message
                 {|{"type":"events_api","envelope_id":"E1","payload":{"type":"event_callback","event":{"type":"app_mention","channel":"C1","user":"U1","text":"hi","ts":"1.0"}}}|});
            Eio.Promise.await silent.closed;
            let replacement = connect () in
            check int "fetched fresh WSS URL on hello timeout reconnect" 2 !fetch_count;
            Eio.Stream.add replacement.incoming
              (Wss_connection.Message
                 {|{"type":"hello","connection_info":{"app_id":"A1"}}|});
            Eio.Promise.await connected_p))))

let test_slack_client_terminal_failed_exits_cleanly () =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      (* Case 1: non-retryable apps.connections.open refusal terminates run *)
      let transport1, _connect1 = fake_slack_transport () in
      let last_state1 = ref S.Disconnected in
      let revoked =
        Slack_app.Slack_api (Slack_app.slack_api_error_of_string "token_revoked")
      in
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
        Slack_socket_client.For_testing.run_with_transport ~on_invalid_bot_identity:ignore
          ~hello_timeout_s:5.0 ~transport:transport1
          ~fetch_url:(fun () -> Error revoked)
          ~claim_hello:(fun ~app_id:_ -> Ok ())
          ~closed_by_other:(fun () -> None)
          ~on_connection_state:(fun st -> last_state1 := st)
          ~sw ~env ~bot_user_id:(Some "UBOT")
          ~reconnect_waits:(waits ~first:0.02 ~max:0.05)
          ~trigger_policy:(fun () -> S.Mention_only)
          ~on_event:(fun _ -> Ok S.Durable_accepted)
          ~on_ambient:(fun _ -> Ok S.Durable_accepted)
          ~on_thread_message:(fun _ -> Ok S.Durable_accepted)
          ());
      check string "non-retryable open failure exits in Failed" "failed"
        (state_kind !last_state1);
      (* Case 2: Identity_rejected closes socket and terminates run *)
      let transport2, connect2 = fake_slack_transport () in
      let last_state2 = ref S.Disconnected in
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
        Eio.Fiber.both
          (fun () ->
            Slack_socket_client.For_testing.run_with_transport ~on_invalid_bot_identity:ignore
              ~hello_timeout_s:5.0 ~transport:transport2
              ~fetch_url:(fun () -> Ok "wss://slack.example/bad")
              ~claim_hello:(fun ~app_id:_ -> Error Slack_app.App_id_mismatch)
              ~closed_by_other:(fun () -> None)
              ~on_connection_state:(fun st -> last_state2 := st)
              ~sw ~env ~bot_user_id:(Some "UBOT")
              ~reconnect_waits:(waits ~first:0.02 ~max:0.05)
              ~trigger_policy:(fun () -> S.Mention_only)
              ~on_event:(fun _ -> Ok S.Durable_accepted)
              ~on_ambient:(fun _ -> Ok S.Durable_accepted)
              ~on_thread_message:(fun _ -> Ok S.Durable_accepted)
              ())
          (fun () ->
            let socket = connect2 () in
            Eio.Stream.add socket.incoming
              (Wss_connection.Message
                 {|{"type":"hello","connection_info":{"app_id":"A_WRONG"}}|});
            Eio.Promise.await socket.closed));
      check string "identity rejection exits in Failed" "failed"
        (state_kind !last_state2);
      Eio.Switch.check sw))

let () =
  run "Slack_gateway_state"
    [ "question controls",
      [ test_case "click is acknowledged once and bound to a label" `Quick test_one_question_receipt
      ; test_case "multi selection requires submission" `Quick test_multiple_selection_requires_submit
      ; test_case "long single selection uses a menu" `Quick test_large_single_question
      ]
    ; "trigger_policy"
      , [ test_case "parse accepts known policies" `Quick
            test_parse_trigger_policy_accepts
        ; test_case "parse rejects unknown / malformed" `Quick
            test_parse_trigger_policy_rejects
        ]
    ; "lifecycle"
      , [ test_case "create is Disconnected" `Quick test_create_is_disconnected
        ; test_case "Connect_requested -> Apps_connections_open" `Quick
            test_connect_requested_opens_url
        ; test_case "open url after fetch" `Quick test_open_url_after_fetch
        ; test_case "hello completes handshake" `Quick test_hello_completes_handshake
        ]
    ; "ack"
      , [ test_case "refused original remains redeliverable" `Quick test_refused_delivery_does_not_mark_original_seen
        ; test_case "events_api defers ACK to host acceptance under All" `Quick
            test_events_api_acks_and_emits_under_all
        ; test_case "no ack when envelope_id absent" `Quick
            test_events_api_no_ack_without_envelope_id
        ; test_case "mention_only suppresses non-mention" `Quick
            test_mention_only_suppresses_non_mention
        ; test_case "app_mention is a mention" `Quick test_app_mention_is_a_mention
        ; test_case "the sender's own workspace" `Quick
            test_events_carry_the_senders_own_workspace
        ]
    ; "ambient"
      , [ test_case "non-passing human message emits ambient" `Quick
            test_non_passing_human_message_emits_ambient
        ; test_case "passing message emits event, not ambient" `Quick
            test_passing_message_emits_event_not_ambient
        ; test_case "bot message is not ambient" `Quick
            test_bot_message_is_not_ambient
        ; test_case "human reaction emits ambient" `Quick
            test_human_reaction_emits_ambient
        ; test_case "reaction on the bot's message is a turn" `Quick
            test_reaction_on_the_bots_message_is_a_turn
        ; test_case "self reaction dropped" `Quick test_self_reaction_dropped
        ]
    ; "direct message"
      , [ test_case "a DM starts a turn without a mention" `Quick
            test_direct_message_starts_a_turn_without_a_mention
        ; test_case "a channel message still needs a mention" `Quick
            test_channel_message_still_needs_a_mention
        ; test_case "a thread reply is the host's call under mention_or_thread" `Quick
            test_a_thread_reply_is_left_to_the_host_only_under_mention_or_thread
        ; test_case "an edit is not a message" `Quick
            test_an_edit_is_not_a_message
        ; test_case "a file share or /me line is a message" `Quick
            test_a_file_share_or_me_line_is_a_message
        ; test_case "a message names its workspace" `Quick
            test_a_message_names_its_workspace
        ; test_case "the app's own DM reply starts nothing" `Quick
            test_the_apps_own_dm_reply_starts_nothing
        ; test_case "a group DM still needs a mention" `Quick
            test_a_group_dm_still_needs_a_mention
        ; test_case "an unknown channel_type is not a DM" `Quick
            test_an_unknown_channel_type_is_not_a_dm
        ; test_case "a feedback click reaches the host" `Quick
            test_a_feedback_click_reaches_the_host
        ; test_case "the stop button reaches the host" `Quick
            test_the_stop_button_reaches_the_host
        ]
    ; "reconnect"
      , [ test_case "disconnect envelope reconnects" `Quick
            test_disconnect_envelope_reconnects
        ; test_case "backoff elapsed reopens url (fresh)" `Quick
            test_backoff_elapsed_reopens_url
        ; test_case "wss_closed in Awaiting_hello reconnects" `Quick
            test_wss_closed_in_awaiting_hello_reconnects
        ; test_case "Hello_timeout in Awaiting_hello closes and reconnects" `Quick
            test_hello_timeout_in_awaiting_hello_closes_and_reconnects
        ; test_case "invalid bot is acknowledged and reported without admission" `Quick
            test_invalid_bot_is_acknowledged_before_reporting
        ; test_case "socket client closes and reconnects on Awaiting_hello timeout" `Quick
            test_slack_client_hello_timeout_closes_and_reconnects
        ; test_case "socket client terminates cleanly on terminal Failed" `Quick
            test_slack_client_terminal_failed_exits_cleanly
        ; test_case "reconnect waits double up to the longest" `Quick
            test_reconnect_waits_double_up_to_the_longest
        ; test_case "a reconnect waits the configured first wait" `Quick
            test_a_reconnect_waits_the_configured_first_wait
        ; test_case "a refused open closes the app" `Quick
            test_refused_open_closes_the_app
        ; test_case "an identity rejection closes and drops the rest" `Quick
            test_identity_rejection_closes_and_drops_the_rest
        ]
    ; "parse"
      , [ test_case "parse hello" `Quick test_parse_envelope_hello
        ; test_case "parse events_api message" `Quick
            test_parse_envelope_events_api_message
        ; test_case "events_api missing payload rejected" `Quick
            test_parse_envelope_events_api_missing_payload_rejected
        ; test_case "events_api missing event rejected" `Quick
            test_parse_envelope_events_api_missing_event_rejected
        ; test_case "disconnect reads top-level reason" `Quick
            test_parse_envelope_disconnect_reads_top_level_reason
        ; test_case "unknown envelope type rejected" `Quick
            test_parse_envelope_unknown_type_rejected
        ; test_case "decode file with everything" `Quick
            test_decode_file_with_everything
        ; test_case "decode file download url falls back to url_private" `Quick
            test_decode_file_download_url_falls_back_to_url_private
        ; test_case "decode file with only an id" `Quick
            test_decode_file_with_only_an_id
        ; test_case "decode file without an id is dropped" `Quick
            test_decode_file_without_an_id_is_dropped
        ; test_case "a malformed access flag keeps the file without confirming access" `Quick
            test_malformed_file_access_keeps_the_listing
        ; test_case "decode unknown file_access is carried" `Quick
            test_decode_unknown_file_access_is_carried
        ; test_case "Slack blocks reach history without action payloads" `Quick
            test_block_content_never_dispatches_an_action
        ; test_case "message with no files decodes empty" `Quick
            test_message_with_no_files_decodes_empty
        ; test_case "file-only message is not blank" `Quick
            test_file_only_message_is_not_blank
        ; test_case "unnamed file still says something" `Quick
            test_unnamed_file_still_says_something
        ; test_case "a Slack Connect file says only its ID came" `Quick
            test_connect_file_says_only_its_id_came
        ; test_case "text-only message is untouched" `Quick
            test_text_only_message_is_untouched
        ; test_case "file caption keeps whitespace and paragraphs" `Quick
            test_file_caption_keeps_paragraphs
        ; test_case "blank optional fields preserve top-level message identity" `Quick
            test_decode_blank_optional_message_fields
        ; test_case "decode message missing fields errors" `Quick
            test_decode_event_message_missing_fields
        ; test_case "decode message mentions and thread parent" `Quick
            test_decode_event_message_reads_mentions_and_thread_parent
        ; test_case "decode reaction_added" `Quick test_decode_event_reaction
        ; test_case "decode reaction_added missing item rejected" `Quick
            test_decode_event_reaction_missing_item_rejected
        ; test_case "decode unknown -> Ignored_event" `Quick
            test_decode_event_unknown_is_ignored_event
        ; test_case "decode agent_view events and context entities" `Quick
            test_decode_agent_view_events_and_context_entities
        ; test_case "decode app_context_changed viewer from the event" `Quick
            test_decode_app_context_changed_user_id
        ; test_case "Slack_tool_approval codec, redaction, blocks, and auth" `Quick
            test_slack_tool_approval_codec_and_blocks
        ; test_case "Tool_approval_action interactive decode and routing" `Quick
            test_tool_approval_interactive_decode_and_routing
        ]
    ; ( "context cache"
      , [ test_case "per-app/team/user keys, clear and isolation" `Quick
            test_context_cache_exact_account
        ; test_case "LRU eviction and max_entries bounds" `Quick
            test_context_cache_lru_eviction_and_bounds
        ] )
    ; ( "same phase"
      , [ test_case "a new retry reason is the same phase" `Quick
            test_same_phase_ignores_retry_details
        ] )
    ; ( "app table"
      , [ test_case "hello checks run in order" `Quick test_hello_checks_run_in_order
        ; test_case "an old file lookup cannot replace a new registration" `Quick
            test_file_lookup_cannot_replace_another_registration
        ; test_case "two Keeper apps on one app both close" `Quick
            test_two_keeper_apps_on_one_app_both_close
        ; test_case "a third Keeper cannot take a contested app" `Quick
            test_later_keepers_cannot_reopen_a_contested_app
        ; test_case "simultaneous claims close every socket" `Quick
            test_three_keepers_claim_simultaneously
        ; test_case "reconnect keeps the verified bot" `Quick
            test_a_reconnect_cannot_switch_bot_identity
        ; test_case "a Keeper app follows its connection" `Quick
            test_a_keeper_app_follows_its_connection
        ; test_case "the loop closes on another app's hello" `Quick
            test_the_loop_closes_on_another_apps_hello
        ; test_case "Keeper app problems name each Keeper" `Quick
            test_keeper_app_problems_name_each_keeper
        ] )
    ]

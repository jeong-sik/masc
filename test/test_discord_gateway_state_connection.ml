open Alcotest
open Test_discord_gateway_state_fixture

module S = Discord_gateway_state

(* ---------------------------------------------------------------- *)
(* step transitions                                                 *)
(* ---------------------------------------------------------------- *)

let mk_config () : S.config =
  { token = "test-token"
  ; intents = [ S.Guilds; S.Guild_messages ]
  ; bot_user_id = None
  ; trigger_policy = S.Mention_only
  }

let has_open_wss effects =
  List.exists (function S.Open_wss _ -> true | _ -> false) effects

let has_send_identify effects =
  List.exists
    (function
      | S.Send_frame { op = S.Op_identify; _ } -> true
      | _ -> false)
    effects

let has_schedule_heartbeat ~interval_ms effects =
  List.exists
    (function
      | S.Schedule_heartbeat { interval_ms = ms } -> ms = interval_ms
      | _ -> false)
    effects

let has_send_heartbeat effects =
  List.exists
    (function
      | S.Send_frame { op = S.Op_heartbeat; _ } -> true
      | _ -> false)
    effects

let status_update_frame effects =
  List.find_map
    (function
      | S.Send_frame ({ op = S.Op_status_update; _ } as frame) -> Some frame
      | _ -> None)
    effects

let has_status_update effects =
  Option.is_some (status_update_frame effects)

let json_field name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None

let test_step_connect_requested () =
  let m = S.create ~config:(mk_config ()) in
  let m', effects = S.step m ~now_mono:0.0 S.Connect_requested in
  (match S.state m' with
   | S.Awaiting_hello -> ()
   | _ -> fail "expected Awaiting_hello after Connect_requested");
  check bool "Open_wss effect emitted" true (has_open_wss effects)

let test_hello_transition () =
  let m = S.create ~config:(mk_config ()) in
  let m, _ = S.step m ~now_mono:0.0 S.Connect_requested in
  let m', effects =
    S.step m ~now_mono:1.0
      (S.Frame_received (hello_frame ~heartbeat_interval:41250))
  in
  (match S.state m' with
   | S.Identifying -> ()
   | _ -> fail "expected Identifying after Hello");
  check bool "Send_frame Op_identify emitted" true (has_send_identify effects);
  check bool "Schedule_heartbeat 41250ms emitted" true
    (has_schedule_heartbeat ~interval_ms:41250 effects)

let test_ready_transition () =
  let m = S.create ~config:(mk_config ()) in
  let m, _ = S.step m ~now_mono:0.0 S.Connect_requested in
  let m, _ =
    S.step m ~now_mono:1.0
      (S.Frame_received (hello_frame ~heartbeat_interval:41250))
  in
  let m', effects =
    S.step m ~now_mono:2.0
      (S.Frame_received
         (ready_frame
            ~session_id:"sess-abc"
            ~resume_url:"wss://gateway-us-east1.discord.gg/"
            ~user_id:"1111"))
  in
  (match S.state m' with
   | S.Connected { session_id = "sess-abc"; _ } -> ()
   | _ -> fail "expected Connected with session_id=sess-abc");
  check bool "Emit_event Ready sess-abc" true
    (has_emit_ready ~session_id:"sess-abc" effects)

let test_connect_failed_schedules_backoff () =
  let m = S.create ~config:(mk_config ()) in
  let m, _ = S.step m ~now_mono:0.0 S.Connect_requested in
  (* Awaiting_hello: a connection attempt is in flight. A DNS/connect failure
     must reconnect with backoff, not unwind out of the drive loop. *)
  let m', effects =
    S.step m ~now_mono:1.0
      (S.Connect_failed { reason = "getaddrinfo returned no result" })
  in
  (match S.state m' with
   | S.Reconnect_pending _ -> ()
   | _ -> fail "expected Reconnect_pending after Connect_failed");
  check bool "Schedule_backoff effect emitted" true
    (List.exists (function S.Schedule_backoff _ -> true | _ -> false) effects);
  check bool "no Open_wss re-emitted synchronously" false (has_open_wss effects)

let test_connect_failed_ignored_when_idle () =
  let m = S.create ~config:(mk_config ()) in
  (* Disconnected: no connection attempt pending, so a stale connect failure
     is ignored (no state change, no backoff). *)
  let m', effects =
    S.step m ~now_mono:0.0 (S.Connect_failed { reason = "stale" })
  in
  (match S.state m' with
   | S.Disconnected -> ()
   | _ -> fail "expected Disconnected unchanged when idle");
  check bool "no Schedule_backoff when idle" false
    (List.exists (function S.Schedule_backoff _ -> true | _ -> false) effects)

let test_heartbeat_tick_when_connected () =
  let m = S.create ~config:(mk_config ()) in
  let m, _ = S.step m ~now_mono:0.0 S.Connect_requested in
  let m, _ =
    S.step m ~now_mono:1.0
      (S.Frame_received (hello_frame ~heartbeat_interval:41250))
  in
  let m, _ =
    S.step m ~now_mono:2.0
      (S.Frame_received
         (ready_frame
            ~session_id:"sess-1"
            ~resume_url:"wss://gateway.discord.gg/"
            ~user_id:"42"))
  in
  let _, effects = S.step m ~now_mono:43.0 S.Heartbeat_tick in
  check bool "heartbeat tick emits Send_frame Op_heartbeat" true
    (has_send_heartbeat effects)

let test_status_change_connected_emits_status_update () =
  let m =
    connected_with_policy ~policy:S.Mention_only ~bot_user_id:"BOT"
  in
  let _, effects = S.step m ~now_mono:3.0 (S.Status_change S.Dnd) in
  let frame =
    match status_update_frame effects with
    | Some frame -> frame
    | None -> fail "expected Op_status_update frame"
  in
  check int "opcode 3" 3 (S.opcode_to_int frame.op);
  check (option int) "no sequence" None frame.s;
  check (option string) "no dispatch event name" None frame.t;
  check (option string) "status=dnd" (Some "dnd")
    (match json_field "status" frame.d with
     | Some (`String s) -> Some s
     | _ -> None);
  check (option bool) "afk=false for dnd" (Some false)
    (match json_field "afk" frame.d with
     | Some (`Bool b) -> Some b
     | _ -> None);
  check bool "activities is empty list" true
    (match json_field "activities" frame.d with
     | Some (`List []) -> true
     | _ -> false);
  check bool "since is null" true
    (match json_field "since" frame.d with
     | Some `Null -> true
     | _ -> false)

let test_status_change_idle_sets_afk () =
  let m =
    connected_with_policy ~policy:S.Mention_only ~bot_user_id:"BOT"
  in
  let _, effects = S.step m ~now_mono:3.0 (S.Status_change S.Idle) in
  let frame =
    match status_update_frame effects with
    | Some frame -> frame
    | None -> fail "expected Op_status_update frame"
  in
  check (option string) "status=idle" (Some "idle")
    (match json_field "status" frame.d with
     | Some (`String s) -> Some s
     | _ -> None);
  check (option bool) "afk=true for idle" (Some true)
    (match json_field "afk" frame.d with
     | Some (`Bool b) -> Some b
     | _ -> None)

let test_status_change_ignored_when_not_connected () =
  let m = S.create ~config:(mk_config ()) in
  let m', effects = S.step m ~now_mono:0.0 (S.Status_change S.Online) in
  (match S.state m' with
   | S.Disconnected -> ()
   | _ -> fail "presence update should not change disconnected state");
  check bool "no status frame while disconnected" false
    (has_status_update effects)

(* ---------------------------------------------------------------- *)
(* Phase 1.4 — reconnect / resume arms                              *)
(* ---------------------------------------------------------------- *)

let has_schedule_backoff effects =
  List.exists (function S.Schedule_backoff _ -> true | _ -> false) effects

let has_close_wss effects =
  List.exists (function S.Close_wss _ -> true | _ -> false) effects

let has_open_wss_url ~url effects =
  List.exists
    (function S.Open_wss { url = u } -> String.equal u url | _ -> false)
    effects

let has_send_resume effects =
  List.exists
    (function
      | S.Send_frame { op = S.Op_resume; _ } -> true
      | _ -> false)
    effects

(* Build a state already at Connected (sess-x), to skip ceremony in
   each test below. *)
let connected_at ~session_id ~resume_url ~user_id =
  let m = S.create ~config:(mk_config ()) in
  let m, _ = S.step m ~now_mono:0.0 S.Connect_requested in
  let m, _ =
    S.step m ~now_mono:1.0
      (S.Frame_received (hello_frame ~heartbeat_interval:41250))
  in
  let m, _ =
    S.step m ~now_mono:2.0
      (S.Frame_received
         (ready_frame ~session_id ~resume_url ~user_id))
  in
  m

let test_wss_closed_from_connected_is_resumable () =
  let m =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume.discord.gg/"
      ~user_id:"42"
  in
  let m', effects =
    S.step m ~now_mono:10.0
      (S.Wss_closed { code = 1006; reason = "network blip" })
  in
  (match S.state m' with
   | S.Reconnect_pending { resumable = true; _ } -> ()
   | _ -> fail "expected Reconnect_pending resumable=true");
  check bool "Schedule_backoff emitted" true
    (has_schedule_backoff effects)

let test_wss_closed_fatal_goes_to_failed () =
  let m =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume.discord.gg/"
      ~user_id:"42"
  in
  let m', effects =
    S.step m ~now_mono:10.0
      (S.Wss_closed { code = 4014; reason = "disallowed intents" })
  in
  (match S.state m' with
   | S.Failed _ -> ()
   | _ -> fail "expected Failed for fatal close code 4014");
  check bool "fatal close releases the socket" true (has_close_wss effects);
  check bool "no Schedule_backoff on fatal close" false
    (has_schedule_backoff effects)

let test_wss_closed_invalidates_session () =
  let connected =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume.discord.gg/"
      ~user_id:"42"
  in
  let check_close code =
    let closed, _ =
      S.step connected ~now_mono:10.0 (S.Wss_closed { code; reason = "" })
    in
    let awaiting_hello, _ = S.step closed ~now_mono:20.0 S.Backoff_elapsed in
    let _, effects =
      S.step awaiting_hello ~now_mono:21.0
        (S.Frame_received (hello_frame ~heartbeat_interval:41250))
    in
    check bool (Printf.sprintf "close %d starts a new session" code)
      true (has_send_identify effects)
  in
  List.iter check_close [4007; 4009]

let test_heartbeat_ack_timeout () =
  let m =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume.discord.gg/"
      ~user_id:"42"
  in
  let m', effects =
    S.step m ~now_mono:10.0 S.Heartbeat_ack_timeout
  in
  (match S.state m' with
   | S.Reconnect_pending { resumable = true; _ } -> ()
   | _ -> fail "expected Reconnect_pending resumable=true");
  check bool "Close_wss emitted" true (has_close_wss effects);
  check bool "Schedule_backoff emitted" true
    (has_schedule_backoff effects)

(* Heartbeats start at Hello, so an unanswered one while Identifying is a
   dead socket as well. On 2026-09-11 an Identify never received READY and
   the ack timeout was ignored 114 times over 78 minutes; only a server
   restart reconnected. *)
let test_heartbeat_ack_timeout_while_identifying () =
  let m = S.create ~config:(mk_config ()) in
  let m, _ = S.step m ~now_mono:0.0 S.Connect_requested in
  let m, _ =
    S.step m ~now_mono:1.0
      (S.Frame_received (hello_frame ~heartbeat_interval:41250))
  in
  (match S.state m with
   | S.Identifying -> ()
   | _ -> fail "expected Identifying after Hello");
  let m', effects = S.step m ~now_mono:50.0 S.Heartbeat_ack_timeout in
  (match S.state m' with
   | S.Reconnect_pending { resumable = false; _ } -> ()
   | _ -> fail "expected Reconnect_pending resumable=false: no session yet");
  check bool "Close_wss emitted" true (has_close_wss effects);
  check bool "Schedule_backoff emitted" true
    (has_schedule_backoff effects)

let test_op_reconnect_from_server () =
  let m =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume.discord.gg/"
      ~user_id:"42"
  in
  let reconnect_frame : S.frame =
    { op = S.Op_reconnect; s = None; t = None; d = `Null }
  in
  let m', effects =
    S.step m ~now_mono:10.0 (S.Frame_received reconnect_frame)
  in
  (match S.state m' with
   | S.Reconnect_pending { resumable = true; _ } -> ()
   | _ -> fail "expected Reconnect_pending after server Op_reconnect");
  check bool "Close_wss + Schedule_backoff" true
    (has_close_wss effects && has_schedule_backoff effects)

let test_op_invalid_session_resumable_true () =
  let m =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume.discord.gg/"
      ~user_id:"42"
  in
  let invalid : S.frame =
    { op = S.Op_invalid_session; s = None; t = None; d = `Bool true }
  in
  let m', effects =
    S.step m ~now_mono:10.0 (S.Frame_received invalid)
  in
  (match S.state m' with
   | S.Reconnect_pending { resumable = true; _ } -> ()
   | _ -> fail "expected Reconnect_pending resumable=true");
  check bool "Schedule_backoff emitted" true
    (has_schedule_backoff effects)

let test_op_invalid_session_resumable_false () =
  let m =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume.discord.gg/"
      ~user_id:"42"
  in
  let invalid : S.frame =
    { op = S.Op_invalid_session; s = None; t = None; d = `Bool false }
  in
  let m', _effects =
    S.step m ~now_mono:10.0 (S.Frame_received invalid)
  in
  (match S.state m' with
   | S.Reconnect_pending { resumable = false; _ } -> ()
   | _ -> fail "expected Reconnect_pending resumable=false")

let test_backoff_elapsed_resumable_uses_resume_url () =
  let m =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume-host.discord.gg/"
      ~user_id:"42"
  in
  let m, _ =
    S.step m ~now_mono:10.0
      (S.Wss_closed { code = 1006; reason = "blip" })
  in
  let m', effects = S.step m ~now_mono:12.0 S.Backoff_elapsed in
  (match S.state m' with
   | S.Awaiting_hello -> ()
   | _ -> fail "expected Awaiting_hello after Backoff_elapsed (resumable)");
  check bool "Open_wss uses resume URL" true
    (has_open_wss_url ~url:"wss://resume-host.discord.gg/" effects)

let test_backoff_elapsed_non_resumable_uses_fresh_url () =
  (* Drive into Reconnect_pending(resumable=false) via
     Op_invalid_session with `d = `Bool false`. *)
  let m =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume-host.discord.gg/"
      ~user_id:"42"
  in
  let invalid : S.frame =
    { op = S.Op_invalid_session; s = None; t = None; d = `Bool false }
  in
  let m, _ = S.step m ~now_mono:10.0 (S.Frame_received invalid) in
  let m', effects = S.step m ~now_mono:12.0 S.Backoff_elapsed in
  (match S.state m' with
   | S.Awaiting_hello -> ()
   | _ -> fail "expected Awaiting_hello after Backoff_elapsed (fresh)");
  check bool "Open_wss uses default gateway URL (not resume URL)" true
    (has_open_wss_url
       ~url:"wss://gateway.discord.gg/?v=10&encoding=json"
       effects)

let test_resume_round_trip_to_connected () =
  let m =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume-host.discord.gg/"
      ~user_id:"42"
  in
  let m, _ =
    S.step m ~now_mono:10.0
      (S.Wss_closed { code = 1006; reason = "blip" })
  in
  let m, _ = S.step m ~now_mono:12.0 S.Backoff_elapsed in
  let m, effects =
    S.step m ~now_mono:13.0
      (S.Frame_received (hello_frame ~heartbeat_interval:41250))
  in
  (match S.state m with
   | S.Resuming -> ()
   | _ -> fail "expected Resuming after Hello on resume path");
  check bool "Send_frame Op_resume emitted (not Identify)" true
    (has_send_resume effects);
  let resumed : S.frame =
    { op = S.Op_dispatch
    ; s = Some 99
    ; t = Some "RESUMED"
    ; d = `Assoc []
    }
  in
  let m', _ = S.step m ~now_mono:14.0 (S.Frame_received resumed) in
  match S.state m' with
  | S.Connected { session_id = "sess-1"; last_seq = Some 99 } -> ()
  | _ -> fail "expected Connected sess-1 last_seq=99 after RESUMED"

(* ---------------------------------------------------------------- *)
(* Phase 1.4c — reconnect safety-net tests                         *)
(* ---------------------------------------------------------------- *)

let test_wss_closed_emits_close_wss () =
  (* Regression: Wss_closed from a connection state must emit Close_wss
     so the I/O layer can clear conn_ref. Without this, a stale conn_ref
     blocks the next Open_wss and the gateway stalls permanently in
     Awaiting_hello. *)
  let m =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume.discord.gg/"
      ~user_id:"42"
  in
  let _m', effects =
    S.step m ~now_mono:10.0
      (S.Wss_closed { code = 1001; reason = "server requested reconnect" })
  in
  check bool "Close_wss emitted on Wss_closed from Connected" true
    (has_close_wss effects);
  check bool "Schedule_backoff also emitted" true
    (has_schedule_backoff effects)

let test_wss_closed_emits_close_wss_from_awaiting_hello () =
  (* Same regression check for Awaiting_hello (WSS opened but no Hello
     received before a remote close). *)
  let config =
    { S.token = "test-token"
    ; intents = [ S.Guilds; S.Message_content ]
    ; bot_user_id = None
    ; trigger_policy = S.Mention_only
    }
  in
  let m, _ = S.step (S.create ~config) ~now_mono:0.0 S.Connect_requested in
  (match S.state m with
   | S.Awaiting_hello -> ()
   | _ -> fail "expected Awaiting_hello");
  let _m', effects =
    S.step m ~now_mono:5.0
      (S.Wss_closed { code = 1000; reason = "remote close" })
  in
  check bool "Close_wss emitted on Wss_closed from Awaiting_hello" true
    (has_close_wss effects)

let test_awaiting_hello_timeout_escapes_to_reconnect () =
  (* Safety-net: Heartbeat_tick after the timeout threshold in
     Awaiting_hello should escape to Reconnect_pending instead of
     staying stuck forever. *)
  let config =
    { S.token = "test-token"
    ; intents = [ S.Guilds; S.Message_content ]
    ; bot_user_id = None
    ; trigger_policy = S.Mention_only
    }
  in
  let m, _ = S.step (S.create ~config) ~now_mono:0.0 S.Connect_requested in
  (match S.state m with
   | S.Awaiting_hello -> ()
   | _ -> fail "expected Awaiting_hello");
  (* Advance time past the 30s timeout *)
  let m', effects =
    S.step m ~now_mono:45.0 S.Heartbeat_tick
  in
  (match S.state m' with
   | S.Reconnect_pending _ -> ()
   | S.Disconnected | S.Awaiting_hello | S.Identifying | S.Resuming
   | S.Connected _ | S.Failed _ ->
     fail "expected Reconnect_pending after Awaiting_hello timeout");
  check bool "Close_wss emitted on Awaiting_hello timeout" true
    (has_close_wss effects);
  check bool "Schedule_backoff emitted" true
    (has_schedule_backoff effects)

let test_hello_timeout_emits_close_wss_and_backoff () =
  let config =
    { S.token = "test-token"
    ; intents = [ S.Guilds; S.Message_content ]
    ; bot_user_id = None
    ; trigger_policy = S.Mention_only
    }
  in
  let initial = S.create ~config in
  let m, _ = S.step initial ~now_mono:0.0 S.Connect_requested in
  let m', effects = S.step m ~now_mono:30.0 S.Hello_timeout in
  (match S.state m' with
   | S.Reconnect_pending { resumable = false; _ } -> ()
   | S.Disconnected | S.Awaiting_hello | S.Identifying | S.Resuming
   | S.Connected _ | S.Reconnect_pending { resumable = true; _ } | S.Failed _ ->
     fail "expected non-resumable Reconnect_pending after initial Hello_timeout");
  check bool "Close_wss emitted on Hello_timeout" true (has_close_wss effects);
  check bool "Schedule_backoff emitted on Hello_timeout" true
    (has_schedule_backoff effects);
  (* Ignored outside Awaiting_hello *)
  let still_disconnected, idle_effects =
    S.step initial ~now_mono:30.0 S.Hello_timeout
  in
  (match S.state still_disconnected with
   | S.Disconnected -> ()
   | S.Awaiting_hello | S.Identifying | S.Resuming | S.Connected _
   | S.Reconnect_pending _ | S.Failed _ ->
     fail "Hello_timeout in Disconnected must not transition");
  check bool "no Close_wss in Disconnected" false (has_close_wss idle_effects);
  check bool "no Schedule_backoff in Disconnected" false
    (has_schedule_backoff idle_effects)

let test_awaiting_hello_before_timeout_stays () =
  (* Heartbeat_tick arriving before the timeout should NOT trigger
     escape — still legitimately waiting for Hello. *)
  let config =
    { S.token = "test-token"
    ; intents = [ S.Guilds; S.Message_content ]
    ; bot_user_id = None
    ; trigger_policy = S.Mention_only
    }
  in
  let m, _ = S.step (S.create ~config) ~now_mono:0.0 S.Connect_requested in
  (* 10s < 30s timeout, should stay in Awaiting_hello *)
  let m', effects =
    S.step m ~now_mono:10.0 S.Heartbeat_tick
  in
  (match S.state m' with
   | S.Awaiting_hello -> ()
   | _ -> fail "expected Awaiting_hello (not timed out yet)");
  check bool "no Schedule_backoff before timeout" false
    (has_schedule_backoff effects)

(* ---------------------------------------------------------------- *)
(* Entry                                                            *)
(* ---------------------------------------------------------------- *)

(* A reader is told about a phase change, not about every gateway event that
   moves the sequence number (RFC-0480 §3.4). *)
let test_same_phase_ignores_sequence_numbers () =
  let connected last_seq = S.Connected { session_id = "fixture"; last_seq } in
  check bool "a new sequence number is the same phase" true
    (S.same_phase (connected (Some 1)) (connected (Some 2)));
  check bool "resuming is another phase" false (S.same_phase S.Resuming (connected None));
  check bool "another failure reason is another phase" false
    (S.same_phase (S.Failed "first") (S.Failed "second"))

let suites =
  [ ( "step transitions"
    , [ test_case "Connect_requested → Awaiting_hello + Open_wss" `Quick
            test_step_connect_requested
      ; test_case "Hello → Identifying + Identify + Schedule_heartbeat"
            `Quick test_hello_transition
      ; test_case "READY → Connected + Emit_event Ready" `Quick
            test_ready_transition
      ; test_case "Heartbeat_tick (Connected) → Send_frame Op_heartbeat"
            `Quick test_heartbeat_tick_when_connected
      ; test_case
            "Connect_failed (Awaiting_hello) → Reconnect_pending + Schedule_backoff"
            `Quick test_connect_failed_schedules_backoff
      ; test_case "Connect_failed (idle) → ignored, no backoff" `Quick
            test_connect_failed_ignored_when_idle
      ] )
  ; ( "presence"
    , [ test_case "Status_change (Connected) → opcode 3 STATUS_UPDATE"
            `Quick test_status_change_connected_emits_status_update
      ; test_case "Status_change Idle sets afk=true" `Quick
            test_status_change_idle_sets_afk
      ; test_case "Status_change ignored before Connected" `Quick
            test_status_change_ignored_when_not_connected
      ] )
  ; ( "reconnect and resume"
    , [ test_case
            "Wss_closed (Connected, non-fatal) → Reconnect_pending(resumable)"
            `Quick test_wss_closed_from_connected_is_resumable
      ; test_case "Wss_closed (code=4014 disallowed intents) → Failed"
            `Quick test_wss_closed_fatal_goes_to_failed
      ; test_case "invalid sequence or timed-out session starts a new session"
            `Quick test_wss_closed_invalidates_session
      ; test_case
            "Heartbeat_ack_timeout (Connected) → Close_wss + Schedule_backoff"
            `Quick test_heartbeat_ack_timeout
      ; test_case
            "Heartbeat_ack_timeout (Identifying) → Close_wss + fresh reconnect"
            `Quick test_heartbeat_ack_timeout_while_identifying
      ; test_case
            "Op_reconnect from server → Close_wss + Schedule_backoff"
            `Quick test_op_reconnect_from_server
      ; test_case
            "Op_invalid_session resumable=true → Reconnect_pending(resumable)"
            `Quick test_op_invalid_session_resumable_true
      ; test_case
            "Op_invalid_session resumable=false → Reconnect_pending(fresh)"
            `Quick test_op_invalid_session_resumable_false
      ; test_case
            "Backoff_elapsed (resumable) opens WSS via resume_gateway_url"
            `Quick test_backoff_elapsed_resumable_uses_resume_url
      ; test_case
            "Backoff_elapsed (non-resumable) opens default gateway URL"
            `Quick test_backoff_elapsed_non_resumable_uses_fresh_url
      ; test_case
            "Resume round trip: Connected → blip → Backoff → Hello → \
             Op_resume → RESUMED → Connected"
            `Quick test_resume_round_trip_to_connected
      ; test_case
            "Wss_closed from Connected emits Close_wss (conn_ref cleanup)"
            `Quick test_wss_closed_emits_close_wss
      ; test_case
            "Wss_closed from Awaiting_hello emits Close_wss"
            `Quick test_wss_closed_emits_close_wss_from_awaiting_hello
      ; test_case
            "Awaiting_hello timeout escapes to Reconnect_pending"
            `Quick test_awaiting_hello_timeout_escapes_to_reconnect
      ; test_case
            "Hello_timeout emits Close_wss and Schedule_backoff"
            `Quick test_hello_timeout_emits_close_wss_and_backoff
      ; test_case
            "Awaiting_hello before timeout stays in Awaiting_hello"
            `Quick test_awaiting_hello_before_timeout_stays
      ] )
  ; ( "same phase"
    , [ test_case "a new sequence number is the same phase" `Quick
            test_same_phase_ignores_sequence_numbers
      ] )
  ]

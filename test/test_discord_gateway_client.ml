open Alcotest

module Client = Discord_gateway_client
module Ingress = Connector_ingress_lane
module State = Discord_gateway_state

let submit_exn ingress ~lane ~event_id run =
  match Ingress.submit ingress ~lane ~event_id run with
  | Ok () -> ()
  | Error error ->
    fail
      ("unexpected connector ingress rejection: "
       ^ Ingress.submit_error_to_string error)
;;

let dummy_frame : State.frame =
  { op = State.Op_hello
  ; s = None
  ; t = None
  ; d = `Assoc [ ("heartbeat_interval", `Int 41_250) ]
  }

let check_continue label input expected =
  check bool label expected
    (Client.For_testing.reader_should_continue_after_input input)

let test_reader_stops_after_close_input () =
  check_continue "close input stops reader"
    (State.Wss_closed { code = 1000; reason = "remote close" })
    false

let test_reader_continues_after_non_close_inputs () =
  let cases =
    [ "connect", State.Connect_requested
    ; "frame", State.Frame_received dummy_frame
    ; "parse_error", State.Frame_parse_error "bad json"
    ; "heartbeat_tick", State.Heartbeat_tick
    ; "heartbeat_ack_timeout", State.Heartbeat_ack_timeout
    ; "hello_timeout", State.Hello_timeout
    ; "backoff_elapsed", State.Backoff_elapsed
    ; "status_change", State.Status_change State.Online
    ]
  in
  List.iter
    (fun (label, input) -> check_continue label input true)
    cases

let test_ingress_isolates_lanes_and_preserves_lane_fifo () =
  Eio_main.run (fun _env ->
    Eio.Switch.run (fun sw ->
      let trace_mutex = Stdlib.Mutex.create () in
      let trace = ref [] in
      let record value =
        Stdlib.Mutex.protect trace_mutex (fun () -> trace := value :: !trace)
      in
      let trace_snapshot () =
        Stdlib.Mutex.protect trace_mutex (fun () -> List.rev !trace)
      in
      let first_started, resolve_first_started = Eio.Promise.create () in
      let release_first, resolve_release_first = Eio.Promise.create () in
      let second_done, resolve_second_done = Eio.Promise.create () in
      let other_done, resolve_other_done = Eio.Promise.create () in
      let ingress =
        Ingress.create
          ~sw
          ~on_failure:(fun failure ->
            fail
              ("unexpected connector callback failure: "
               ^ Ingress.failure_reason_to_string failure.reason))
          ()
      in
      let event opaque_id : Ingress.event_id =
        { source = "test"; opaque_id }
      in
      submit_exn
        ingress
        ~lane:(Ingress.Keeper_lane "keeper-a")
        ~event_id:(event "first")
        (fun () ->
           record "first-start";
           Eio.Promise.resolve resolve_first_started ();
           Eio.Promise.await release_first;
           record "first-end");
      Eio.Promise.await first_started;
      submit_exn
        ingress
        ~lane:(Ingress.Keeper_lane "keeper-a")
        ~event_id:(event "second")
        (fun () ->
           record "second";
           Eio.Promise.resolve resolve_second_done ());
      submit_exn
        ingress
        ~lane:(Ingress.Keeper_lane "keeper-b")
        ~event_id:(event "other")
        (fun () ->
           record "other";
           Eio.Promise.resolve resolve_other_done ());
      Eio.Promise.await other_done;
      check
        bool
        "blocked lane did not block another Keeper lane"
        false
        (List.mem "second" (trace_snapshot ()));
      Eio.Promise.resolve resolve_release_first ();
      Eio.Promise.await second_done;
      let same_lane_trace =
        trace_snapshot () |> List.filter (fun value -> value <> "other")
      in
      check
        (list string)
        "same Keeper lane retains connector arrival order"
        [ "first-start"; "first-end"; "second" ]
        same_lane_trace))

let test_ingress_observes_callback_failure_and_continues () =
  Eio_main.run (fun _env ->
    Eio.Switch.run (fun sw ->
      let failure_seen, resolve_failure_seen = Eio.Promise.create () in
      let later_done, resolve_later_done = Eio.Promise.create () in
      let observed = ref None in
      let ingress =
        Ingress.create
          ~sw
          ~on_failure:(fun failure ->
            observed := Some failure;
            Eio.Promise.resolve resolve_failure_seen ())
          ()
      in
      let lane = Ingress.Keeper_lane "keeper-a" in
      submit_exn
        ingress
        ~lane
        ~event_id:{ source = "test"; opaque_id = "failed" }
        (fun () -> failwith "callback boom");
      submit_exn
        ingress
        ~lane
        ~event_id:{ source = "test"; opaque_id = "later" }
        (fun () -> Eio.Promise.resolve resolve_later_done ());
      Eio.Promise.await failure_seen;
      Eio.Promise.await later_done;
      match !observed with
      | None -> fail "callback failure was not observed"
      | Some failure ->
        check
          string
          "failure retains exact event identity"
          "test:failed"
          (Ingress.event_id_to_string failure.event_id);
        check
          string
          "failure retains Keeper lane"
          "keeper:keeper-a"
          (Ingress.lane_to_string failure.lane);
        check
          bool
          "failure detail is explicit"
          true
          (String.length (Ingress.failure_reason_to_string failure.reason) > 0)))

let test_ingress_dispatcher_has_switch_scoped_lifetime () =
  Eio_main.run (fun _env ->
    Eio.Switch.run (fun sw ->
      ignore
        (Ingress.create
           ~sw
           ~on_failure:(fun failure ->
            fail
               ("unexpected connector callback failure: "
                ^ Ingress.failure_reason_to_string failure.reason))
           ())))

let test_ingress_rejects_submission_after_owner_release () =
  Eio_main.run (fun _env ->
    let ingress =
      Eio.Switch.run (fun sw ->
        Ingress.create
          ~sw
          ~on_failure:(fun failure ->
            fail
              ("unexpected connector callback failure: "
               ^ Ingress.failure_reason_to_string failure.reason))
          ())
    in
    match
      Ingress.submit
        ingress
        ~lane:(Ingress.Keeper_lane "keeper-a")
        ~event_id:{ source = "test"; opaque_id = "after-release" }
        (fun () -> fail "released ingress executed callback")
    with
    | Error Ingress.Owner_unavailable -> ()
    | Ok () -> fail "released ingress accepted callback")

let test_ingress_accounts_for_accepted_work_at_owner_release () =
  let exception Owner_cancelled in
  Eio_main.run (fun _env ->
    let queued_runs = ref [] in
    let failures = ref [] in
    let lane_a = Ingress.Keeper_lane "keeper-a" in
    let lane_b = Ingress.Keeper_lane "keeper-b" in
    let event opaque_id : Ingress.event_id = { source = "test"; opaque_id } in
    let active_event = event "a1" in
    let queued = [ lane_a, event "a2"; lane_a, event "a3"; lane_b, event "b1" ] in
    let first_started, resolve_first_started = Eio.Promise.create () in
    let blocked, _ = Eio.Promise.create () in
    let owner_cancelled =
      try
        Eio.Switch.run (fun sw ->
          let ingress =
            Ingress.create
              ~sw
              ~on_failure:(fun failure ->
                Eio.Fiber.check ();
                failures := failure :: !failures)
              ()
          in
          submit_exn ingress ~lane:lane_a ~event_id:active_event (fun () ->
            Eio.Promise.resolve resolve_first_started ();
            Eio.Promise.await blocked);
          Eio.Promise.await first_started;
          (* Submission only broadcasts to the run queue. Without yielding,
             these jobs remain queued until the owner is cancelled. *)
          List.iter
            (fun (lane, event_id) ->
               submit_exn ingress ~lane ~event_id (fun () ->
                 queued_runs := event_id :: !queued_runs))
            queued;
          Eio.Switch.fail sw Owner_cancelled;
          Eio.Cancel.protect (fun () ->
            (match
               Ingress.submit
                 ingress
                 ~lane:lane_b
                 ~event_id:(event "b-after-fail")
                 (fun () -> queued_runs := event "b-after-fail" :: !queued_runs)
             with
             | Error Ingress.Owner_unavailable -> ()
             | Ok () -> fail "failed owner switch accepted new ingress work");
            Eio.Fiber.yield ()));
        false
      with Owner_cancelled -> true
    in
    check bool "owner cancellation retains the original exception" true owner_cancelled;
    check int "queued callbacks never execute" 0 (List.length !queued_runs);
    let observed = List.rev !failures in
    check int "every accepted event has exactly one failure" 4 (List.length observed);
    let failure_for lane event_id =
      let matching =
        List.filter
          (fun (failure : Ingress.failure) -> failure.event_id = event_id)
          observed
      in
      match matching with
      | [ failure ] ->
        check bool "failure retains its Keeper lane" true (failure.lane = lane);
        failure
      | matches ->
        failf
          "expected one failure for %s, got %d"
          (Ingress.event_id_to_string event_id)
          (List.length matches)
    in
    check bool "active callback reports cancellation" true
      (match (failure_for lane_a active_event).reason with
       | Ingress.Callback_cancelled _ -> true
       | Ingress.Callback_raised _ | Ingress.Owner_released -> false);
    List.iter
      (fun (lane, event_id) ->
         check bool "queued callback reports owner release" true
           (match (failure_for lane event_id).reason with
            | Ingress.Owner_released -> true
            | Ingress.Callback_raised _ | Ingress.Callback_cancelled _ -> false))
      queued;
    let released_a =
      List.filter_map
        (fun (failure : Ingress.failure) ->
           match failure.reason with
           | Ingress.Owner_released when failure.lane = lane_a ->
             Some failure.event_id.opaque_id
           | Ingress.Owner_released
           | Ingress.Callback_raised _
           | Ingress.Callback_cancelled _ -> None)
        observed
    in
    check (list string) "queued failures preserve same-lane FIFO"
      [ "a2"; "a3" ] released_a)

(* -- the policy the step loop judges by -------------------------- *)

(* The client is what makes a policy change take effect without a restart: the
   state machine is pure and would go on deciding with whatever [config] it was
   built with. So the property under test is not "the state machine reads
   config" — [test_discord_gateway_state] covers that — but "the step the run
   loop takes carries the policy as it is right now".

   Deleting the [with_trigger_policy] call inside
   [Client.For_testing.step_with_current_policy] must turn these red. *)

let config_with policy : State.config =
  { token = "bot-token"; intents = []; bot_user_id = None; trigger_policy = policy }
;;

let policy_after ~built_with ~now_returning =
  let state = State.create ~config:(config_with built_with) in
  let stepped, (_ : State.gateway_effect list) =
    Client.For_testing.step_with_current_policy state
      ~trigger_policy:(fun () -> now_returning)
      ~now_mono:0.0
      State.Connect_requested
  in
  (State.config stepped).trigger_policy
;;

let policy_name = State.trigger_policy_to_string

let test_step_takes_the_current_policy () =
  check string "a policy changed after connect governs the next step"
    (policy_name State.All)
    (policy_name (policy_after ~built_with:State.Mention_only ~now_returning:State.All))
;;

let test_step_keeps_an_unchanged_policy () =
  check string "an unchanged policy survives the step"
    (policy_name State.Mention_only)
    (policy_name
       (policy_after ~built_with:State.Mention_only ~now_returning:State.Mention_only))
;;

(* The reader is called per step, not once: a client that cached the first
   answer would pass the two checks above and still need a reconnect. *)
let test_step_rereads_the_policy_each_time () =
  let answers = ref [ State.Mention_only; State.All; State.Mention_or_thread ] in
  let next () =
    match !answers with
    | [] -> fail "policy reader called more often than the test has answers"
    | a :: rest -> answers := rest; a
  in
  let state = ref (State.create ~config:(config_with State.Mention_only)) in
  let seen =
    List.map
      (fun () ->
        let s', (_ : State.gateway_effect list) =
          Client.For_testing.step_with_current_policy !state
            ~trigger_policy:next ~now_mono:0.0 State.Connect_requested
        in
        state := s';
        policy_name (State.config s').trigger_policy)
      [ (); (); () ]
  in
  check (list string) "each step took the reading current at that step"
    [ policy_name State.Mention_only
    ; policy_name State.All
    ; policy_name State.Mention_or_thread
    ]
    seen
;;

type socket =
  { incoming : Discord_wss_connection.inbound Eio.Stream.t
  ; outgoing : State.frame Eio.Stream.t
  ; closed : unit Eio.Promise.t
  ; close : unit -> unit
  ; spawn : (unit -> unit) -> unit
  }

let fake_gateway () =
  let connections = Eio.Stream.create 1 in
  let transport : socket Client.For_testing.transport =
    { connect = (fun ~sw ~url:_ ->
        let closed, close = Eio.Promise.create () in
        let socket =
          { incoming = Eio.Stream.create 16
          ; outgoing = Eio.Stream.create 16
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
    ; send_text = (fun socket json ->
        match State.parse_frame (Yojson.Safe.from_string json) with
        | Ok frame -> Eio.Stream.add socket.outgoing frame
        | Error message -> fail ("invalid outbound frame: " ^ message))
    ; close = (fun socket -> socket.close ())
    ; spawn = (fun socket f -> socket.spawn f)
    }
  in
  transport, (fun () -> Eio.Stream.take connections)
;;

let send socket frame =
  let json = State.encode_frame frame |> Yojson.Safe.to_string in
  Eio.Stream.add socket.incoming (Discord_wss_connection.Message json)
;;

let dispatch socket seq name payload =
  send socket { op = State.Op_dispatch; s = Some seq; t = Some name; d = payload }
;;

let send_ready socket =
  dispatch socket 1 "READY"
    (`Assoc
       [ "session_id", `String "session";
         "resume_gateway_url", `String "wss://gateway.example/";
         "user", `Assoc [ "id", `String "42" ];
         "guilds", `List [] ])
;;

let send_message socket ~triggered seq =
  let mentions = if triggered then [ `Assoc [ "id", `String "42" ] ] else [] in
  let content = if triggered then "<@42> message" else "message" in
  dispatch socket seq "MESSAGE_CREATE"
    (`Assoc
       [ "id", `String (string_of_int seq)
       ; "channel_id", `String "10"
       ; "author", `Assoc [ "id", `String "20" ]
       ; "content", `String content
       ; "mentions", `List mentions ])
;;

let hello ?(heartbeat_interval_ms = 60_000) socket expected =
  send socket
    { dummy_frame with d = `Assoc [ "heartbeat_interval", `Int heartbeat_interval_ms ] };
  let frame = Eio.Stream.take socket.outgoing in
  check int "gateway opcode"
    (State.opcode_to_int expected) (State.opcode_to_int frame.op);
  frame
;;

let expect_resume socket seq =
  let frame = hello socket State.Op_resume in
  let open Yojson.Safe.Util in
  check string "resumed session" "session" (frame.d |> member "session_id" |> to_string);
  check int "last admitted sequence" seq (frame.d |> member "seq" |> to_int)
;;

let test_heartbeat_and_resume_while_dispatch_is_blocked () =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let transport, connect = fake_gateway () in
      let ready, signal_ready = Eio.Promise.create () in
      let first_started, signal_first = Eio.Promise.create () in
      let release_first, unblock_first = Eio.Promise.create () in
      let replay_started, signal_replay = Eio.Promise.create () in
      let release_replay, unblock_replay = Eio.Promise.create () in
      let final_delivered, signal_final = Eio.Promise.create () in
      let calls = ref [] in
      let deliver route message_id =
        calls := (route ^ message_id) :: !calls;
        match message_id with
        | "2" -> Eio.Promise.resolve signal_first (); Eio.Promise.await release_first
        | "4" -> Eio.Promise.resolve signal_replay (); Eio.Promise.await release_replay
        | "6" -> Eio.Promise.resolve signal_final ()
        | _ -> ()
      in
      let on_event = function
        | Client.Ready _ -> Eio.Promise.resolve signal_ready ()
        | Message_create { message_id; _ } -> deliver "triggered " message_id
        | Reaction_add _ | Thread_tracked _ | Threads_bulk_tracked _
        | Thread_removed _ | Ignored _ -> fail "unexpected triggered dispatch"
      in
      let on_ambient = function
        | Client.Message_create { message_id; _ } -> deliver "ambient " message_id
        | Ready _ | Reaction_add _ | Thread_tracked _ | Threads_bulk_tracked _
        | Thread_removed _ | Ignored _ -> fail "unexpected ambient dispatch"
      in
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 15. (fun () ->
        Eio.Fiber.first
          (fun () ->
            Client.For_testing.run_with_transport ~transport ~dispatch_capacity:1
              ~sw ~env ~token:"test-token" ~intents:[]
              ~trigger_policy:(fun () -> State.Mention_only)
              ~on_event ~on_ambient ~on_interaction:ignore ~on_phase_change:ignore ())
          (fun () ->
            let socket = connect () in
            ignore (hello ~heartbeat_interval_ms:1_000 socket State.Op_identify : State.frame);
            send_ready socket;
            Eio.Promise.await ready;
            send_message socket ~triggered:false 2;
            Eio.Promise.await first_started;
            send_message socket ~triggered:true 3;
            send socket { op = State.Op_heartbeat; s = None; t = None; d = `Null };
            let heartbeat = Eio.Stream.take socket.outgoing in
            check int "heartbeat while callback is blocked" 1
              (State.opcode_to_int heartbeat.op);
            check int "heartbeat includes latest accepted frame" 3
              (Yojson.Safe.Util.to_int heartbeat.d);
            let ack () =
              send socket { op = State.Op_heartbeat_ack; s = None; t = None; d = `Null }
            in
            ack ();
            let periodic = Eio.Stream.take socket.outgoing in
            check int "scheduled heartbeat while callback is blocked"
              (State.opcode_to_int State.Op_heartbeat) (State.opcode_to_int periodic.op);
            check int "scheduled heartbeat includes latest accepted frame" 3
              (Yojson.Safe.Util.to_int periodic.d);
            ack ();
            check (list string) "later callback waits" [ "ambient 2" ] !calls;
            send_message socket ~triggered:false 4;
            send_message socket ~triggered:true 5;
            Eio.Promise.await socket.closed;
            Eio.Promise.resolve unblock_first ();
            let failed_replacement = connect () in
            Eio.Stream.add failed_replacement.incoming
              (Discord_wss_connection.Closed { code = 4000; reason = "before HELLO" });
            let replay = connect () in
            expect_resume replay 3;
            send_message replay ~triggered:false 4;
            Eio.Promise.await replay_started;
            send_message replay ~triggered:true 5;
            send_message replay ~triggered:false 6;
            Eio.Promise.await replay.closed;
            Eio.Promise.resolve unblock_replay ();
            let continued = connect () in
            expect_resume continued 5;
            send_message continued ~triggered:false 6;
            dispatch continued 7 "RESUMED" (`Assoc []);
            Eio.Promise.await final_delivered;
            check (list string) "ordered callbacks across both resumptions"
              [ "ambient 2"; "triggered 3"; "ambient 4"; "triggered 5"; "ambient 6" ]
              (List.rev !calls)))))
;;

exception Callback_failed

let test_dispatch_failure_is_gateway_local () =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let transport, connect = fake_gateway () in
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10. (fun () ->
        Eio.Fiber.first
          (fun () ->
            match
              Client.For_testing.run_with_transport ~transport ~dispatch_capacity:1
                ~sw ~env ~token:"test-token" ~intents:[]
                ~trigger_policy:(fun () -> State.All)
                ~on_event:(fun _ -> raise Callback_failed)
                ~on_ambient:ignore ~on_interaction:ignore ~on_phase_change:ignore ()
            with
            | () -> fail "the gateway returned without the callback exception"
            | exception Callback_failed -> ())
          (fun () ->
            let socket = connect () in
            ignore (hello socket State.Op_identify : State.frame);
            send_ready socket;
            Eio.Fiber.await_cancel ()));
      Eio.Switch.check sw;
      check bool "ended gateway no longer reports a live connection" true
        (State.same_phase (Client.connection_state ()) State.Disconnected);
      Client.set_presence State.Online))
;;

let test_initial_awaiting_hello_times_out_and_reconnects () =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let transport, connect = fake_gateway () in
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10. (fun () ->
        Eio.Fiber.first
          (fun () ->
            Client.For_testing.run_with_transport ~hello_timeout_s:0.05
              ~transport ~dispatch_capacity:1
              ~sw ~env ~token:"test-token" ~intents:[]
              ~trigger_policy:(fun () -> State.Mention_only)
              ~on_event:ignore ~on_ambient:ignore ~on_interaction:ignore
              ~on_phase_change:ignore ())
          (fun () ->
            let silent_initial = connect () in
            (* Never send Op_hello: heartbeat_ms remains None, yet the explicit
               hello deadline must close this socket and trigger reconnect. *)
            Eio.Promise.await silent_initial.closed;
            let replacement = connect () in
            ignore (hello replacement State.Op_identify : State.frame)))))
;;

let test_terminal_failed_exits_cleanly () =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let transport, connect = fake_gateway () in
      let ready, signal_ready = Eio.Promise.create () in
      let on_event = function
        | Client.Ready _ -> Eio.Promise.resolve signal_ready ()
        | Message_create _ | Reaction_add _ | Thread_tracked _
        | Threads_bulk_tracked _ | Thread_removed _ | Ignored _ -> ()
      in
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
        Eio.Fiber.both
          (fun () ->
            Client.For_testing.run_with_transport ~transport ~dispatch_capacity:1
              ~sw ~env ~token:"test-token" ~intents:[]
              ~trigger_policy:(fun () -> State.Mention_only)
              ~on_event ~on_ambient:ignore ~on_interaction:ignore
              ~on_phase_change:ignore ())
          (fun () ->
            let socket = connect () in
            ignore (hello ~heartbeat_interval_ms:200 socket State.Op_identify : State.frame);
            send_ready socket;
            Eio.Promise.await ready;
            Eio.Stream.add socket.incoming
              (Discord_wss_connection.Closed
                 { code = 4014; reason = "disallowed intents" });
            Eio.Promise.await socket.closed));
      Eio.Switch.check sw;
      (match Client.connection_state () with
       | State.Failed _ -> ()
       | State.Disconnected | State.Awaiting_hello | State.Identifying
       | State.Resuming | State.Connected _ | State.Reconnect_pending _ ->
         fail "expected Failed connection_state after fatal Discord close");
      Client.set_presence State.Online))
;;

let () =
  run "discord_gateway_client"
    [
      ( "trigger_policy_injection"
      , [
          test_case "the step takes the policy current at that moment" `Quick
            test_step_takes_the_current_policy
        ; test_case "an unchanged policy survives the step" `Quick
            test_step_keeps_an_unchanged_policy
        ; test_case "the policy is re-read on every step" `Quick
            test_step_rereads_the_policy_each_time
        ] )
    ; ( "reader_policy"
      , [
          test_case "stops after WSS close input" `Quick
            test_reader_stops_after_close_input
        ; test_case "continues after non-close inputs" `Quick
            test_reader_continues_after_non_close_inputs
        ] )
    ; ( "dispatch"
      , [ test_case
            "heartbeat and resume advance independently of ordered callbacks"
            `Quick
            test_heartbeat_and_resume_while_dispatch_is_blocked
        ; test_case "callback failure ends only the gateway" `Quick
            test_dispatch_failure_is_gateway_local
        ; test_case "initial Awaiting_hello times out before first Op_hello and reconnects"
            `Quick test_initial_awaiting_hello_times_out_and_reconnects
        ; test_case "terminal Failed exits drive, ticker and dispatch cleanly"
            `Quick test_terminal_failed_exits_cleanly
        ] )
    ; ( "ingress_lanes"
      , [ test_case
            "blocked callback isolates lanes and preserves same-lane FIFO"
            `Quick
            test_ingress_isolates_lanes_and_preserves_lane_fifo
        ; test_case
            "callback failure is observed and later work continues"
            `Quick
            test_ingress_observes_callback_failure_and_continues
        ; test_case
            "dispatcher ends with its owner switch"
            `Quick
            test_ingress_dispatcher_has_switch_scoped_lifetime
        ; test_case
            "submission after owner release is rejected"
            `Quick
            test_ingress_rejects_submission_after_owner_release
        ; test_case
            "accepted work is accounted for at owner release"
            `Quick
            test_ingress_accounts_for_accepted_work_at_owner_release
        ] )
    ]

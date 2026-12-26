open Alcotest

let with_env f = Eio_main.run (fun env -> Eio.Switch.run (fun sw -> f env sw))

let test_ticker_stops_with_the_observer_stream () = with_env (fun env sw ->
  let calls = ref 0 in
  Server_machine_spectator.For_testing.with_step
    (fun ~config:_ ~machine:_ -> incr calls; Ok ())
    (fun () ->
      let stop_promise, stop = Eio.Promise.create () in
      Server_machine_spectator.start ~sw ~clock:(Eio.Stdenv.clock env) ~stop_promise
        ~machine:Masc.Machine_lane.Msx
        ~config:(Masc.Workspace.default_config "/fixture");
      Eio.Time.sleep (Eio.Stdenv.clock env) 0.45;
      check bool "the active spectator advanced the machine" true (!calls > 0);
      Eio.Promise.resolve stop ();
      let stopped = !calls in
      Eio.Time.sleep (Eio.Stdenv.clock env) 0.45;
      check int "a closed stream advances nothing more" stopped !calls))

let test_viewers_share_one_clock () = with_env (fun _env sw ->
  let clock = Eio_mock.Clock.make () in
  let steps = ref 0 in
  let steps_after event =
    let before = !steps in
    event ();
    for _ = 1 to 20 do Eio.Fiber.yield () done;
    !steps - before in
  let next_step_is_due () = Eio_mock.Clock.advance clock in
  Server_machine_spectator.For_testing.with_step
    (fun ~config:_ ~machine:_ -> incr steps; Ok ())
    (fun () ->
      let viewer () =
        let stop_promise, stop = Eio.Promise.create () in
        Server_machine_spectator.start ~sw ~clock ~stop_promise
          ~machine:Masc.Machine_lane.Msx
          ~config:(Masc.Workspace.default_config "/fixture");
        stop in
      let first = viewer () in
      let second = viewer () in
      check int "two viewers start one clock" 1 (steps_after ignore);
      check int "which steps once each time it is due" 1 (steps_after next_step_is_due);
      ignore (steps_after (Eio.Promise.resolve first));
      check int "the viewer who stays keeps the game going" 1 (steps_after next_step_is_due);
      ignore (steps_after (Eio.Promise.resolve second));
      check bool "it stops with the last viewer" false (Eio_mock.Clock.try_advance clock)))

let test_ticker_retries_an_unavailable_worker () = with_env (fun env sw ->
  let calls = ref 0 in
  Server_machine_spectator.For_testing.with_step
    (fun ~config:_ ~machine:_ ->
      incr calls;
      if !calls = 1 then
        Error (Server_machine_spectator.Unavailable "worker temporarily unavailable")
      else Ok ())
    (fun () ->
      let stop_promise, stop = Eio.Promise.create () in
      Server_machine_spectator.start ~sw ~clock:(Eio.Stdenv.clock env) ~stop_promise
        ~machine:Masc.Machine_lane.Msx
        ~config:(Masc.Workspace.default_config "/fixture");
      Eio.Time.sleep (Eio.Stdenv.clock env) 2.2;
      check bool "a transient unavailable worker is tried again" true (!calls >= 2);
      Eio.Promise.resolve stop ()))

let test_observer_machine_query () =
  List.iter
    (fun (target, expected) ->
      match Server_machine_spectator.machine_of_request_target target with
      | Ok machine ->
          check string "the selected machine survives the query" expected
            (Option.value ~default:"" (Option.map Masc.Machine_lane.to_wire machine))
      | Error detail -> fail detail)
    [ "/mcp?sse_kind=observer", ""
    ; "/mcp?sse_kind=observer&machine=msx", "msx"
    ; "/mcp?sse_kind=observer&machine=dos", "dos" ];
  match Server_machine_spectator.machine_of_request_target "/mcp?sse_kind=observer&machine=other" with
  | Error _ -> ()
  | Ok _ -> fail "an unknown machine was admitted"

let () =
  run "machine spectator"
    [ "lifecycle", [ test_case "ticker stops with its observer stream" `Quick
        test_ticker_stops_with_the_observer_stream
      ; test_case "two viewers share one clock" `Quick
        test_viewers_share_one_clock
      ; test_case "an unavailable worker is retried" `Quick
        test_ticker_retries_an_unavailable_worker ]
    ; "query", [ test_case "only a named machine is admitted" `Quick
        test_observer_machine_query ] ]

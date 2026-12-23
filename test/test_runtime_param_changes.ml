open Alcotest
open Masc

let make_meta name : Keeper_meta_contract.keeper_meta =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [
          ("name", `String name);
          ("trace_id", `String ("trace-" ^ name));
          ("activation_mode", `String "manual");
        ])
  with
  | Ok meta -> meta
  | Error err -> fail ("meta_of_json failed: " ^ err)

let expect_runtime_param_request_error ~label decode body expected =
  match decode body with
  | Error error ->
    check string label expected
      (Server_runtime_param_request.error_message error)
  | Ok _ -> fail (Printf.sprintf "accepted invalid runtime-param request: %s" body)

let test_runtime_param_request_admission () =
  (match
     Server_runtime_param_request.decode_set
       {|{"param_key":"keeper.max_turns","value":12}|}
   with
   | Ok request ->
     check string "set key" "keeper.max_turns"
       (Server_runtime_param_request.set_param_key request);
     check bool "set value" true
       (Yojson.Safe.equal (`Int 12)
          (Server_runtime_param_request.set_value request))
   | Error error -> fail (Server_runtime_param_request.error_message error));
  (match
     Server_runtime_param_request.decode_clear
       {|{"param_key":"keeper.max_turns"}|}
   with
   | Ok request ->
     check string "clear key" "keeper.max_turns"
       (Server_runtime_param_request.clear_param_key request)
   | Error error -> fail (Server_runtime_param_request.error_message error));
  (match
     Server_runtime_param_request.decode_set
       {|{"param_key":"feature.flag","value":null}|}
   with
   | Ok request ->
     check bool "explicit null remains a present value" true
       (Yojson.Safe.equal `Null
          (Server_runtime_param_request.set_value request))
   | Error error -> fail (Server_runtime_param_request.error_message error));
  List.iter
    (fun (label, decode, body, expected) ->
       expect_runtime_param_request_error ~label decode body expected)
    [ ( "object required"
      , Server_runtime_param_request.decode_set
      , "[]"
      , "request body must be an object" )
    ; ( "key required"
      , Server_runtime_param_request.decode_set
      , {|{"value":1}|}
      , "param_key is required" )
    ; ( "key type"
      , Server_runtime_param_request.decode_set
      , {|{"param_key":1,"value":1}|}
      , "param_key must be a string" )
    ; ( "blank key"
      , Server_runtime_param_request.decode_set
      , {|{"param_key":"  ","value":1}|}
      , "param_key is required" )
    ; ( "duplicate key"
      , Server_runtime_param_request.decode_set
      , {|{"param_key":"a","param_key":"b","value":1}|}
      , "duplicate param_key field" )
    ; ( "value required"
      , Server_runtime_param_request.decode_set
      , {|{"param_key":"keeper.max_turns"}|}
      , "value is required" )
    ; ( "duplicate value"
      , Server_runtime_param_request.decode_set
      , {|{"param_key":"keeper.max_turns","value":1,"value":2}|}
      , "duplicate value field" )
    ];
  expect_runtime_param_request_error
    ~label:"canonical clear key"
    Server_runtime_param_request.decode_clear
    {|{"param_key":" keeper.max_turns "}|}
    "param_key must not contain surrounding whitespace";
  match Server_runtime_param_request.decode_clear "{" with
  | Error error ->
    let message = Server_runtime_param_request.error_message error in
    check bool "malformed JSON is classified" true
      (String.starts_with ~prefix:"Invalid JSON:" message)
  | Ok _ -> fail "accepted malformed runtime-param request"

let test_cadence_change_wakes_only_live_sleepers_when_shortened () =
  let base_path = "/tmp/test_runtime_param_keeper_wakeup" in
  Keeper_registry.For_testing.clear ();
  Fun.protect
    ~finally:(fun () -> Keeper_registry.For_testing.clear ())
    (fun () ->
      let first =
        Keeper_registry.For_testing.register ~base_path "first" (make_meta "first")
      in
      let second =
        Keeper_registry.For_testing.register ~base_path "second" (make_meta "second")
      in
      (* A failing lane stays Running and carries a turn failure observation. *)
      Keeper_registry.increment_turn_failures ~base_path "second";
      let in_flight =
        Keeper_registry.For_testing.register
          ~base_path
          "in-flight"
          (make_meta "in-flight")
      in
      let awake =
        Keeper_registry.For_testing.register
          ~base_path
          "awake-pre-turn"
          (make_meta "awake-pre-turn")
      in
      let observation_token = Masc.Keeper_turn_observation_token.fresh () in
      Keeper_registry.mark_turn_started ~turn_id:1 ~observation_token
        ~base_path
        ~wake:Keeper_registry.Proactive_tick
        "in-flight";
      Atomic.set first.cadence_sleeping true;
      Atomic.set second.cadence_sleeping true;
      let unrelated =
        Server_routes_http_routes_activity.wake_keepers_after_runtime_param_change
          ~base_path
          ~param_key:"keeper.max_turns"
          ~previous_interval_s:300
          ~new_interval_s:30
      in
      check bool "unrelated param has no wake effect" true
        (Option.is_none unrelated);
      check bool "unrelated param keeps first asleep" true
        (Atomic.get first.cadence_sleeping);
      check bool "unrelated param keeps second asleep" true
        (Atomic.get second.cadence_sleeping);
      let summary =
        Server_routes_http_routes_activity.wake_keepers_after_runtime_param_change
          ~base_path
          ~param_key:
            (Runtime_params.key Runtime_settings.keeper_keepalive_interval_sec)
          ~previous_interval_s:300
          ~new_interval_s:30
        |> Option.value ~default:`Null
      in
      let open Yojson.Safe.Util in
      check bool "cadence change consumes first sleeper" false
        (Atomic.get first.cadence_sleeping);
      check bool "cadence decrease consumes failing sleeper" false
        (Atomic.get second.cadence_sleeping);
      check bool "cadence decrease does not mark an active turn sleeping" false
        (Atomic.get in_flight.cadence_sleeping);
      check bool "cadence decrease does not queue during pre-turn work" false
        (Atomic.get awake.cadence_sleeping);
      check int "summary requested all live lanes" 4
        (summary |> member "requested" |> to_int);
      check int "summary signaled both sleepers" 2
        (summary |> member "signaled" |> to_int);
      check int "summary exposes in-flight deferral" 1
        (summary |> member "deferred_in_flight" |> to_int);
      check int "summary exposes awake pre-turn deferral" 1
        (summary |> member "deferred_awake" |> to_int);
      check bool "summary does not claim full delivery" false
        (summary |> member "fully_signaled" |> to_bool);
      Atomic.set first.cadence_sleeping true;
      Atomic.set second.cadence_sleeping true;
      let lengthened =
        Server_routes_http_routes_activity.wake_keepers_after_runtime_param_change
          ~base_path
          ~param_key:
            (Runtime_params.key Runtime_settings.keeper_keepalive_interval_sec)
          ~previous_interval_s:30
          ~new_interval_s:300
        |> Option.value ~default:`Null
      in
      check bool "cadence increase keeps running sleeper asleep" true
        (Atomic.get first.cadence_sleeping);
      check bool "cadence increase keeps failing sleeper asleep" true
        (Atomic.get second.cadence_sleeping);
      check int "lengthening requests no wakes" 0
        (lengthened |> member "requested" |> to_int);
      check string "lengthening is explicit" "lengthened"
        (lengthened |> member "change" |> to_string);
      let unchanged =
        Server_routes_http_routes_activity.wake_keepers_after_runtime_param_change
          ~base_path
          ~param_key:
            (Runtime_params.key Runtime_settings.keeper_keepalive_interval_sec)
          ~previous_interval_s:300
          ~new_interval_s:300
        |> Option.value ~default:`Null
      in
      check int "unchanged cadence requests no wakes" 0
        (unchanged |> member "requested" |> to_int);
      check string "unchanged cadence is explicit" "unchanged"
        (unchanged |> member "change" |> to_string))

let test_cadence_mutation_and_wake_are_serialized () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let param_key =
    Runtime_params.key Runtime_settings.keeper_keepalive_interval_sec
  in
  let first_entered, resolve_first_entered = Eio.Promise.create () in
  let release_first, resolve_release_first = Eio.Promise.create () in
  let second_attempting, resolve_second_attempting = Eio.Promise.create () in
  let second_entered = Atomic.make false in
  let first_done, resolve_first_done = Eio.Promise.create () in
  let second_done, resolve_second_done = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let result =
      Server_routes_http_routes_activity.mutate_runtime_param_with_effects
        ~base_path:"/tmp/test_cadence_effect_serialization"
        ~param_key
        (fun () ->
          Eio.Promise.resolve resolve_first_entered ();
          Eio.Promise.await release_first;
          Ok
            { Runtime_params.old_value = `Int 300
            ; new_value = `Int 30
            })
    in
    Eio.Promise.resolve resolve_first_done result);
  Eio.Promise.await first_entered;
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Promise.resolve resolve_second_attempting ();
    let result =
      Server_routes_http_routes_activity.mutate_runtime_param_with_effects
        ~base_path:"/tmp/test_cadence_effect_serialization"
        ~param_key
        (fun () ->
          Atomic.set second_entered true;
          Ok
            { Runtime_params.old_value = `Int 30
            ; new_value = `Int 600
            })
    in
    Eio.Promise.resolve resolve_second_done result);
  Eio.Promise.await second_attempting;
  Eio.Fiber.yield ();
  check bool "later cadence mutation waits through the earlier wake" false
    (Atomic.get second_entered);
  Eio.Promise.resolve resolve_release_first ();
  ignore (Eio.Promise.await first_done);
  ignore (Eio.Promise.await second_done);
  check bool "later cadence mutation enters after wake completion" true
    (Atomic.get second_entered)

let () =
  run "Runtime parameter changes"
    [ ( "runtime_params",
        [ test_case "request admission is typed and strict" `Quick
            test_runtime_param_request_admission
        ; test_case "cadence decrease wakes only live sleepers" `Quick
            test_cadence_change_wakes_only_live_sleepers_when_shortened
        ; test_case "cadence mutation and wake are serialized" `Quick
            test_cadence_mutation_and_wake_are_serialized
        ] )
    ]

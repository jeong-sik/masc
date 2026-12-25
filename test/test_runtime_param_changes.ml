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

let test_shorter_interval_wakes_only_sleepers () =
  let base_path = "/tmp/test_shorter_interval_wakes_sleepers" in
  Keeper_registry.For_testing.clear ();
  Fun.protect
    ~finally:(fun () -> Keeper_registry.For_testing.clear ())
    (fun () ->
      let register name =
        Keeper_registry.For_testing.register ~base_path name (make_meta name)
      in
      let first = register "first" in
      let second = register "second" in
      (* A failing lane stays Running and carries a turn failure observation. *)
      Keeper_registry.increment_turn_failures ~base_path "second";
      let in_turn = register "in-turn" in
      Keeper_registry.mark_turn_started ~turn_id:1
        ~observation_token:(Masc.Keeper_turn_observation_token.fresh ())
        ~base_path
        ~wake:Keeper_registry.Proactive_tick
        "in-turn";
      let asleep () =
        ( Atomic.get first.cadence_sleeping
        , Atomic.get second.cadence_sleeping
        , Atomic.get in_turn.cadence_sleeping )
      in
      let expect label expected ~previous_interval_s ~new_interval_s =
        Atomic.set first.cadence_sleeping true;
        Atomic.set second.cadence_sleeping true;
        Server_keeper_cadence.wake_sleepers_if_shorter
          ~base_path
          ~previous_interval_s
          ~new_interval_s;
        check (triple bool bool bool) label expected (asleep ())
      in
      expect "a longer time leaves both asleep" (true, true, false)
        ~previous_interval_s:30 ~new_interval_s:300;
      expect "the same time leaves both asleep" (true, true, false)
        ~previous_interval_s:300 ~new_interval_s:300;
      expect "a shorter time wakes both" (false, false, false)
        ~previous_interval_s:300 ~new_interval_s:30)

let () =
  run "Runtime parameter changes"
    [ ( "runtime_params",
        [ test_case "request admission is typed and strict" `Quick
            test_runtime_param_request_admission
        ; test_case "a shorter interval wakes the Keepers asleep on it" `Quick
            test_shorter_interval_wakes_only_sleepers
        ] )
    ]

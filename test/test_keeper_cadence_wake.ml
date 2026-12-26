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
      let sleeping entry = (Keeper_registry.turns_here entry).cadence_sleeping in
      let is_asleep entry = Atomic.get (sleeping entry) in
      let fall_asleep entry = Atomic.set (sleeping entry) true in
      let asleep () =
        ( is_asleep first
        , is_asleep second
        , is_asleep in_turn )
      in
      let expect label expected ~previous_interval_s ~new_interval_s =
        fall_asleep first;
        fall_asleep second;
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
  run "Keeper cadence"
    [ ( "interval",
        [ test_case "a shorter interval wakes the Keepers asleep on it" `Quick
            test_shorter_interval_wakes_only_sleepers
        ] )
    ]

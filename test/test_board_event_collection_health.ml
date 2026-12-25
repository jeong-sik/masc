(** A Keeper whose Board events could not be collected shows in the fleet
    health until a collection succeeds. *)

open Alcotest
module BE = Masc.Keeper_heartbeat_loop_board_events

let test_collection_failure_health_degrades_and_clears () =
  let base_path = "/tmp/masc-board-collection-health-test" in
  let keeper_name = "reactive-keeper" in
  BE.For_testing.reset ();
  Fun.protect
    ~finally:BE.For_testing.reset
    (fun () ->
      BE.For_testing.record_collection_failure
        ~base_path
        ~keeper_name
        ~message:"board store unavailable";
      let failed = BE.fleet_health_json ~base_path ~keeper_names:[ keeper_name ] in
      let open Yojson.Safe.Util in
      check string "collection health degraded" "degraded"
        (failed |> member "status" |> to_string);
      check bool "collection health requires operator action" true
        (failed |> member "operator_action_required" |> to_bool);
      check int "failed keeper count" 1
        (failed |> member "failures" |> to_list |> List.length);
      check bool "failure reason surfaced" true
        (failed |> member "status_reasons" |> to_list
         |> List.map to_string
         |> List.exists (String.equal "board_event_collection_failure"));
      let failure =
        failed |> member "failures" |> to_list |> function
        | [ value ] -> value
        | values -> failf "expected one failure, got %d" (List.length values)
      in
      check string "failure keeper" keeper_name
        (failure |> member "keeper_name" |> to_string);
      check string "failure message" "board store unavailable"
        (failure |> member "last_error_message" |> to_string);
      BE.For_testing.clear_collection_failure ~base_path ~keeper_name;
      let cleared = BE.fleet_health_json ~base_path ~keeper_names:[ keeper_name ] in
      check string "collection health clears after success" "ok"
        (cleared |> member "status" |> to_string);
      check bool "collection health no longer requires action" false
        (cleared |> member "operator_action_required" |> to_bool);
      check int "cleared failed keeper count" 0
        (cleared |> member "failures" |> to_list |> List.length))

let () =
  run "board_event_collection_health"
    [
      ( "fleet health",
        [
          test_case "a collection failure degrades it until one succeeds" `Quick
            test_collection_failure_health_degrades_and_clears;
        ] );
    ]

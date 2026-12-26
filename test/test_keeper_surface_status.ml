(* Keeper surface_status.

   keeper_surface_status derives a display status from keeper_health and emits
   it as a string. These tests pin the wire string for each keeper-health
   state. *)

module K = Masc.Keeper_status_runtime
open Alcotest

let test_producer_behavior () =
  let surface = K.keeper_surface_status in
  check string "healthy -> active" "active" (surface Keeper_types.KH_healthy);
  check string "idle health -> idle" "idle"
    (surface Keeper_types.KH_idle);
  (* Still executing turns: the failure is carried by health, not by this
     word. *)
  check string "failing health -> active" "active" (surface Keeper_types.KH_failing);
  check string "offline health -> offline" "offline"
    (surface Keeper_types.KH_offline)

(* [health] and [status] answer from different vocabularies. A row built from
   a fresh workspace cannot show that: it spells both fields "offline",
   legitimately. *)
let test_health_and_status_differ_on_healthy () =
  check string "health says healthy" "healthy"
    (K.keeper_health_to_string Keeper_types.KH_healthy);
  check string "status spells the same reading active" "active"
    (K.keeper_surface_status Keeper_types.KH_healthy)


let () =
  run "keeper_surface_status"
    [
      ( "keeper_surface_status",
        [
          test_case "producer behavior preserved" `Quick test_producer_behavior;
          test_case "health and status differ on healthy" `Quick
            test_health_and_status_differ_on_healthy;
        ] );
    ]

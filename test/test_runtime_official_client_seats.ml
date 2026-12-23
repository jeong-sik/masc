(* Seats of official client accounts: one number per account, one scheduler
   per account while the server runs (RFC exact-lane-walks-one-slot-list
   section 3.6). The published table lives for the whole process, so each
   case names its own accounts. *)

open Alcotest
module Seats = Runtime_official_client_seats
module Slot_scheduler = Llm_provider.Slot_scheduler

let max_slots ~provider_id =
  match Seats.scheduler ~provider_id with
  | Some scheduler -> Some (Slot_scheduler.snapshot scheduler).Slot_scheduler.max_slots
  | None -> None
;;

(* An account is named once for each runtime it answers with. *)
let test_an_account_has_one_scheduler () =
  Seats.publish [ "agree_a", 2; "agree_b", 3; "agree_a", 2 ];
  check (option int) "account a" (Some 2) (max_slots ~provider_id:"agree_a");
  check (option int) "account b" (Some 3) (max_slots ~provider_id:"agree_b");
  check (option int) "an account no publish named" None (max_slots ~provider_id:"agree_none")
;;

(* A new number reconfigures the account's scheduler instead of replacing it,
   so a seat taken before goes back to the scheduler that counts it. *)
let test_a_new_number_reconfigures_the_same_scheduler () =
  Seats.publish [ "renumber_a", 1 ];
  let before =
    match Seats.scheduler ~provider_id:"renumber_a" with
    | Some scheduler -> scheduler
    | None -> fail "the published account has no scheduler"
  in
  check bool "a seat is free" true (Slot_scheduler.try_acquire before);
  Seats.publish [ "renumber_a", 3 ];
  (match Seats.scheduler ~provider_id:"renumber_a" with
   | Some after -> check bool "the same scheduler" true (after == before)
   | None -> fail "the account lost its scheduler");
  check (option int) "the new number" (Some 3) (max_slots ~provider_id:"renumber_a");
  Slot_scheduler.release before;
  check
    int
    "the seat taken before went back"
    0
    (Slot_scheduler.snapshot before).Slot_scheduler.active
;;

let test_an_account_left_out_keeps_its_scheduler () =
  Seats.publish [ "kept_a", 2 ];
  Seats.publish [ "kept_b", 1 ];
  check (option int) "the account left out" (Some 2) (max_slots ~provider_id:"kept_a");
  check (option int) "the account published" (Some 1) (max_slots ~provider_id:"kept_b")
;;

let () =
  run
    "runtime_official_client_seats"
    [ ( "official client seats"
      , [ test_case "an account has one scheduler" `Quick test_an_account_has_one_scheduler
        ; test_case
            "a new number reconfigures the same scheduler"
            `Quick
            test_a_new_number_reconfigures_the_same_scheduler
        ; test_case
            "an account left out keeps its scheduler"
            `Quick
            test_an_account_left_out_keeps_its_scheduler
        ] )
    ]
;;

(* A fork's client process takes a seat of its account, the seat an exact
   lane's client takes (RFC a-fork-is-admitted-from-facts section 3.2). The
   fixture declares max-concurrent for the claude_code account, so the
   account publishes seats. *)

open Alcotest
module F = Exact_output_fixture
module Slot_scheduler = Llm_provider.Slot_scheduler

let runtime () =
  match Runtime.get_runtime_by_id F.cli_primary_runtime with
  | Some runtime -> runtime
  | None -> failf "fixture runtime %s must exist" F.cli_primary_runtime
;;

let scheduler runtime =
  match Masc.Exact_lane_slots.account_scheduler runtime with
  | Some scheduler -> scheduler
  | None -> fail "the fixture account published no seats"
;;

let take_every_seat scheduler =
  let seats = (Slot_scheduler.snapshot scheduler).Slot_scheduler.max_slots in
  for _ = 1 to seats do
    check bool "a free seat" true (Slot_scheduler.try_acquire scheduler)
  done;
  seats
;;

let give_back scheduler count =
  for _ = 1 to count do
    Slot_scheduler.release scheduler
  done
;;

let test_a_candidate_with_a_fallback_is_busy_while_every_seat_is_taken () =
  F.with_official_client_runtimes
  @@ fun () ->
  Eio_main.run
  @@ fun _env ->
  let runtime = runtime () in
  let scheduler = scheduler runtime in
  let seats = take_every_seat scheduler in
  let account = runtime.Runtime_instance.provider.Runtime_schema.id in
  let on_busy error =
    match Keeper_provider_refusal.of_core_error error with
    | Some (Account_busy { provider; account_id }) ->
      check (pair string string) "the refusal names the account"
        (account, account) (provider, account_id)
    | Some (Key_refused _ | Spawn_refused _) | None -> fail "expected a typed account-busy refusal"
  in
  Masc.Keeper_turn_account.with_account_seat ~has_remaining_candidates:true ~runtime ~on_busy
    (fun () -> fail "the client started while every seat was taken");
  give_back scheduler seats
;;

let test_a_final_candidate_waits_for_a_seat_and_gives_it_back () =
  F.with_official_client_runtimes
  @@ fun () ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  (* The wait is bounded on the context clock, as a Keeper's call slot is. *)
  Masc_test_deps.init_eio_clock ~sw env;
  let runtime = runtime () in
  let scheduler = scheduler runtime in
  let seats = take_every_seat scheduler in
  let started = ref false in
  Eio.Fiber.both
    (fun () ->
       Masc.Keeper_turn_account.with_account_seat ~has_remaining_candidates:false ~runtime
         ~on_busy:(fun (_ : Agent_core.Error.t) -> fail "a final candidate waits, not refuses")
         (fun () -> started := true))
    (fun () ->
       Eio.Fiber.yield ();
       check bool "the client waits while every seat is taken" false !started;
       Slot_scheduler.release scheduler);
  check bool "the client started once a seat came back" true !started;
  check int "the fork gave its seat back" (seats - 1)
    (Slot_scheduler.snapshot scheduler).Slot_scheduler.active;
  give_back scheduler (seats - 1)
;;

let () =
  run "keeper_fork_account_seat"
    [ ( "seat"
      , [ test_case "a candidate with a fallback is busy while every seat is taken" `Quick
            test_a_candidate_with_a_fallback_is_busy_while_every_seat_is_taken
        ; test_case "a final candidate waits for a seat and gives it back" `Quick
            test_a_final_candidate_waits_for_a_seat_and_gives_it_back
        ] )
    ]
;;

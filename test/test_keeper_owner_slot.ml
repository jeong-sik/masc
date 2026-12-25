open Alcotest
open Masc
open Test_keeper_owner_fixture

module Chat_operation = Keeper_owner.Chat_operation

(* The Owner answers commands in mailbox order. A forked request reaches the
   mailbox before the forking fiber resumes, so once a read sent after it
   returns, the Owner holds the request behind the busy slot. *)
let await_request_kept owner =
  ignore (owner_ok (Keeper_owner.list_queued_operations owner ~after_sequence:None ~limit:1))
;;

(* Cross-lane exclusion. The autonomous-vs-autonomous case is pinned above;
   this is the pair that actually occurs in production, where a chat operation
   holds the turn and the keepalive cycle finds it taken.

   What the exclusion protects is a single-writer invariant, not a preference:
   a turn drives the per-Keeper turn FSM through
   [Keeper_registry.set_turn_phase], which resolves each transition against the
   current phase and raises [Turn_phase_transition_violation] for a forbidden
   one. Two turns on one Keeper would each transition from whatever the other
   left behind, so interleaving does not corrupt state quietly — it raises.
   Measured over 2026-08-10..12 on the live fleet: 162,813 turn-phase
   transitions, 0 violations.

   An autonomous request made while the chat operation holds the turn waits
   for that turn to end and then runs on its own lane (RFC
   a-keeper-takes-every-waiting-message-in-one-turn 4.1-3). *)
let test_chat_lane_holder_blocks_autonomous_admission () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let chat_started, resolve_chat_started = Eio.Promise.create () in
  let release, resolve_release = Eio.Promise.create () in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    (match claim () with
     | Error error -> fail (Keeper_owner_error.error_to_string error)
     | Ok None -> fail "chat runner did not find its FIFO head"
     | Ok (Some _) -> ());
    Eio.Promise.resolve resolve_chat_started ();
    Eio.Promise.await release;
    Keeper_operation_runner.Operation_succeeded { outcome_ref = "turn:cross-lane" }
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some execute)
         ~keeper_name:"cross-lane-exclusion"
         ~initial_meta:(Some (make_meta "cross-lane-exclusion"))
         ())
  in
  ignore
    (owner_ok
       (Keeper_owner.submit_operation
          owner
          ~operation_id:(operation_id "kmsg-cross-lane")
          ~source:operation_source
          ~input:(operation_input "held")));
  Eio.Promise.await chat_started;
  (match Keeper_owner.turn_in_flight owner with
   | Some { lane = Keeper_turn_slot.Chat_operation; _ } -> ()
   | Some { lane = _; _ } -> fail "chat operation did not take the turn lane"
   | None -> fail "no turn in flight while the chat runner was executing");
  let autonomous_ran = ref false in
  let autonomous = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      autonomous
      (Keeper_owner.run_autonomous_turn owner (fun () ->
         (match Keeper_owner.turn_in_flight owner with
          | Some { lane = Keeper_turn_slot.Autonomous; _ } -> ()
          | Some { lane = _; _ } | None ->
            fail "the autonomous child ran outside its own turn lane");
         autonomous_ran := true)));
  await_request_kept owner;
  check bool "the request waits while the chat operation holds the turn" false !autonomous_ran;
  (match Keeper_owner.turn_in_flight owner with
   | Some { lane = Keeper_turn_slot.Chat_operation; _ } -> ()
   | Some { lane = _; _ } -> fail "the waiting request took the chat operation's lane"
   | None -> fail "the chat operation lost the turn while a request waited");
  Eio.Promise.resolve resolve_release ();
  match Eio.Stream.take autonomous with
  | Ok (`Ran ()) -> ()
  | Ok (`Busy block) ->
    fail ("the waiting request was sent away: " ^ Keeper_turn_slot.autonomous_block_to_string block)
  | Ok `Interrupted -> fail "nothing interrupted the waiting request"
  | Error error -> fail ("the waiting request failed: " ^ Keeper_owner_error.error_to_string error)
;;

let test_only_current_chat_child_can_claim use_retired =
  Eio_main.run @@ fun _ -> Eio.Switch.run @@ fun sw ->
  let old_claim = ref None in
  let started, start = Eio.Promise.create () in
  let release, resume = Eio.Promise.create () in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    (match !old_claim with
     | None -> old_claim := Some claim
     | Some _ -> Eio.Promise.resolve start (); Eio.Promise.await release);
    match claim () with
    | Ok (Some _) -> Keeper_operation_runner.Operation_succeeded {outcome_ref="current-chat-child"}
    | Ok None | Error _ ->
      Keeper_operation_runner.Operation_failed {kind=Chat_operation.No_queued_operation;
        detail="lost the selected row";issue = None; outcome_ref=None}
  in
  let name = if use_retired then "retired-chat-child" else "manual-chat-claim" in
  let owner =
    start_owner_with_executor ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:(Some execute) ~keeper_name:name
      ~initial_meta:(Some (make_meta name)) () |> owner_ok in
  let submit label =
    let id = operation_id label in
    Keeper_owner.submit_operation owner ~operation_id:id ~source:operation_source
      ~input:(operation_input label) |> owner_ok |> ignore;
    id in
  let first = submit "kmsg-owner-first-executor" in
  ignore (await_terminal owner first 1_000);
  let second = submit "kmsg-owner-second-executor" in
  Eio.Promise.await started;
  let outside = if use_retired then (Option.get !old_claim) ()
    else Keeper_owner.claim_next_operation owner in
  let before = Keeper_owner.operation_projection owner in
  Eio.Promise.resolve resume ();
  check bool "outside claim refused" true (owner_ok outside = None);
  check bool "no row left running for the wrong child" true
    (before.running_operation_id = None && before.has_claimable_queued);
  let settled = await_terminal owner second 1_000 in
  check bool "selected child completed the original" true
    (match settled.state with Chat_operation.Succeeded _ -> true | _ -> false)
;;

let test_keeper_owners_do_not_cross_block () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let blocked, resolve_blocked = Eio.Promise.create () in
  let release, resolve_release = Eio.Promise.create () in
  let first =
    owner_ok
      (start_owner
         ~sw
         ~store:
           { replace =
               (fun _ ->
                  Eio.Promise.resolve resolve_blocked ();
                  Eio.Promise.await release;
                  Ok ())
           ; remove = (fun _ -> Ok ())
           }
         ~keeper_name:"independent-first"
         ~initial_meta:(Some (make_meta "independent-first")))
  in
  let second =
    owner_ok
      (start_owner
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~keeper_name:"independent-second"
         ~initial_meta:(Some (make_meta "independent-second")))
  in
  Eio.Fiber.fork ~sw (fun () ->
    ignore
      (Keeper_owner.apply_meta
         first
         (assign_task "blocked")));
  Eio.Promise.await blocked;
  let accepted =
    owner_ok
      (Keeper_owner.submit_operation
         second
         ~operation_id:(operation_id "kmsg-independent-second")
         ~source:operation_source
         ~input:(operation_input "must not cross-block"))
  in
  check bool "second Keeper accepts while first is blocked" false accepted.existing;
  Eio.Promise.resolve resolve_release ()
;;

let test_owner_linearizes_autonomous_and_chat_children () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let autonomous_started, resolve_autonomous_started = Eio.Promise.create () in
  let release_autonomous, resolve_release_autonomous = Eio.Promise.create () in
  let operation_started, resolve_operation_started = Eio.Promise.create () in
  let second_ran = ref false in
  let second_ran_before_chat = ref None in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    match claim () with
    | Error error -> fail (Keeper_owner_error.error_to_string error)
    | Ok None -> fail "chat operation disappeared before Owner claim"
    | Ok (Some (operation : Chat_operation.t)) ->
      second_ran_before_chat := Some !second_ran;
      Eio.Promise.resolve resolve_operation_started ();
      Keeper_operation_runner.Operation_succeeded
        { outcome_ref =
            "turn:" ^ Chat_operation.Operation_id.to_string operation.operation_id
        }
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"single-turn-owner"
         ~initial_meta:(Some (make_meta "single-turn-owner"))
         ())
  in
  let autonomous_result = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    let result =
      Keeper_owner.run_autonomous_turn owner (fun () ->
        Eio.Promise.resolve resolve_autonomous_started ();
        Eio.Promise.await release_autonomous;
        42)
    in
    Eio.Stream.add autonomous_result result);
  Eio.Promise.await autonomous_started;
  (match Keeper_owner.turn_in_flight owner with
   | Some { lane = Keeper_turn_slot.Autonomous; _ } -> ()
   | Some _ -> fail "Owner projected the wrong active turn lane"
   | None -> fail "Owner did not project the autonomous child");
  let operation_id = operation_id "kmsg-single-turn-owner" in
  let accepted =
    owner_ok
      (Keeper_owner.submit_operation
         owner
         ~operation_id
         ~source:operation_source
         ~input:(operation_input "wait behind autonomous"))
  in
  (match accepted.operation.state with
   | Chat_operation.Queued -> ()
   | state ->
     fail
       ("chat operation started beside autonomous child: "
        ^ Chat_operation.state_to_string state));
  (* A second request waits for the line's next turn; the Owner keeps one
     waiting request, so a third is answered busy. *)
  let second_result = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      second_result
      (Keeper_owner.run_autonomous_turn owner (fun () ->
         second_ran := true;
         43)));
  await_request_kept owner;
  check bool "the second request waits behind the running child" false !second_ran;
  (match Keeper_owner.run_autonomous_turn owner (fun () -> fail "busy child ran") with
   | Ok (`Busy (Keeper_turn_slot.Turn_busy (Some { lane = Keeper_turn_slot.Autonomous; _ }))) -> ()
   | Ok (`Busy _) -> fail "busy result projected the wrong lane"
   | Ok (`Ran _) -> fail "Owner admitted two autonomous children"
   | Ok `Interrupted -> fail "nothing interrupted the refused autonomous lane"
   | Error error -> fail (Keeper_owner_error.error_to_string error));
  (match Keeper_owner.run_maintenance_if_idle owner (fun () -> fail "busy maintenance ran") with
   | Ok (`Busy (Keeper_turn_slot.Turn_busy (Some { lane = Keeper_turn_slot.Autonomous; _ }))) -> ()
   | Ok (`Busy _) -> fail "maintenance busy result projected the wrong lane"
   | Ok (`Ran _) -> fail "Owner admitted maintenance beside autonomous"
   | Error error -> fail (Keeper_owner_error.error_to_string error));
  Eio.Promise.resolve resolve_release_autonomous ();
  (match Eio.Stream.take autonomous_result with
   | Ok (`Ran 42) -> ()
   | Ok (`Ran value) -> failf "wrong autonomous result: %d" value
   | Ok (`Busy _) -> fail "first autonomous child was reported busy"
   | Ok `Interrupted -> fail "first autonomous child was reported interrupted"
   | Error error -> fail (Keeper_owner_error.error_to_string error));
  Eio.Promise.await operation_started;
  let terminal = await_terminal owner operation_id 1_000 in
  (match terminal.state with
   | Chat_operation.Succeeded _ -> ()
   | state ->
     fail
       ("queued operation did not run after autonomous release: "
        ^ Chat_operation.state_to_string state));
  check (option bool) "the queued chat runs before the waiting request" (Some false)
    !second_ran_before_chat;
  (match Eio.Stream.take second_result with
   | Ok (`Ran 43) -> ()
   | Ok (`Ran value) -> failf "wrong second autonomous result: %d" value
   | Ok (`Busy block) ->
     fail ("the waiting request was sent away: " ^ Keeper_turn_slot.autonomous_block_to_string block)
   | Ok `Interrupted -> fail "nothing interrupted the waiting request"
   | Error error -> fail (Keeper_owner_error.error_to_string error));
  check bool "Owner clears active turn projection" true (Option.is_none (Keeper_owner.turn_in_flight owner))
;;

let test_unready_chat_queue_does_not_block_autonomous () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let operation_executor ~sw:_ ~keeper_name:_ ~claim:_ =
    fail "unready operation runner must not start"
  in
  let owner =
    owner_ok
      (start_owner_with_executor_ready
         ~operation_ready:(fun ~keeper_name:_ -> false)
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"unready-chat-owner"
         ~initial_meta:(Some (make_meta "unready-chat-owner"))
         ())
  in
  let operation_id = operation_id "kmsg-unready-chat-owner" in
  ignore
    (owner_ok
       (Keeper_owner.submit_operation
          owner
          ~operation_id
          ~source:operation_source
          ~input:(operation_input "remain queued")));
  (match Keeper_owner.run_autonomous_turn owner (fun () -> 7) with
   | Ok (`Ran value) -> check int "autonomous callback ran" 7 value
   | Ok `Interrupted -> fail "nothing interrupted the autonomous callback"
   | Ok (`Busy block) ->
     fail
       ("unclaimable chat queue blocked autonomous work: "
        ^ Keeper_turn_slot.autonomous_block_to_string block)
   | Error error -> fail (Keeper_owner_error.error_to_string error));
  let observed = Option.get (owner_ok (Keeper_owner.exact_operation owner operation_id)) in
  match observed.state with
  | Chat_operation.Queued -> ()
  | state ->
    fail
      ("autonomous work mutated the unready chat operation: "
       ^ Chat_operation.state_to_string state)
;;

let test_autonomous_children_of_distinct_owners_do_not_cross_block () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let first_started, resolve_first_started = Eio.Promise.create () in
  let release_first, resolve_release_first = Eio.Promise.create () in
  let start keeper_name =
    owner_ok
      (start_owner
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~keeper_name
         ~initial_meta:(Some (make_meta keeper_name)))
  in
  let first = start "turn-owner-first" in
  let second = start "turn-owner-second" in
  Eio.Fiber.fork ~sw (fun () ->
    ignore
      (Keeper_owner.run_autonomous_turn first (fun () ->
         Eio.Promise.resolve resolve_first_started ();
         Eio.Promise.await release_first)));
  Eio.Promise.await first_started;
  (match Keeper_owner.run_autonomous_turn second (fun () -> 7) with
   | Ok (`Ran 7) -> ()
   | Ok (`Ran value) -> failf "wrong second Owner result: %d" value
   | Ok `Interrupted -> fail "nothing interrupted the second Keeper's autonomous child"
   | Ok (`Busy _) -> fail "one Keeper blocked another Keeper's autonomous child"
   | Error error -> fail (Keeper_owner_error.error_to_string error));
  Eio.Promise.resolve resolve_release_first ()
;;

(* A chat runner for the alternation tests. Each claimed operation records
   itself in [order], reports its id on [started] and runs until [release]
   hands it a value. *)
let blocking_chat_runner ~order ~started ~release ~sw:_ ~keeper_name:_ ~claim =
  let operation = Option.get (owner_ok (claim ())) in
  let id = Chat_operation.Operation_id.to_string operation.Chat_operation.operation_id in
  order := ("chat:" ^ id) :: !order;
  Eio.Stream.add started id;
  Eio.Stream.take release;
  Keeper_operation_runner.Operation_succeeded { outcome_ref = "turn:" ^ id }
;;

let within ~clock label f =
  try Eio.Time.with_timeout_exn clock fixture_start_deadline_s f with
  | Eio.Time.Timeout -> fail (label ^ " did not happen within the fixture deadline")
;;

let expect_autonomous_ran label = function
  | Ok (`Ran ()) -> ()
  | Ok (`Busy block) -> fail (label ^ " was sent away: " ^ Keeper_turn_slot.autonomous_block_to_string block)
  | Ok `Interrupted -> fail (label ^ " was reported interrupted")
  | Error error -> fail (label ^ " failed: " ^ Keeper_owner_error.error_to_string error)
;;

let start_alternation_owner ~sw ~order ~started ~release name =
  owner_ok
    (start_owner_with_executor
       ~sw
       ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
       ~operation_executor:(Some (blocking_chat_runner ~order ~started ~release))
       ~keeper_name:name
       ~initial_meta:(Some (make_meta name))
       ())
;;

let submit_message owner id =
  ignore
    (owner_ok
       (Keeper_owner.submit_operation
          owner
          ~operation_id:(operation_id id)
          ~source:operation_source
          ~input:(operation_input id)))
;;

(* #46120. A freed slot went to chat first, so an autonomous turn with input
   waited behind every message that arrived while a chat turn ran; over
   2026-11-20..27, 101 of 8,106 reservations waited more than 30 minutes.
   The lines now alternate: an autonomous turn offered while a chat turn
   holds the slot stays with the Owner and takes the slot when that turn
   ends, ahead of a message queued in the meantime. The same scenario,
   written against main's busy answer and re-offer, failed on main
   (evidence commit 8bb051fda7510, Test run 46029100359). *)
let test_waiting_autonomous_turn_takes_the_slot_after_one_chat_turn () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let order = ref [] in
  let started = Eio.Stream.create 4 and release = Eio.Stream.create 4 in
  let owner = start_alternation_owner ~sw ~order ~started ~release "slot-alternation" in
  submit_message owner "kmsg-first";
  check string "the first message takes the free slot" "kmsg-first" (next_started ~clock started);
  let autonomous = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      autonomous
      (Keeper_owner.run_autonomous_turn owner (fun () ->
         order := "autonomous" :: !order)));
  await_request_kept owner;
  submit_message owner "kmsg-second";
  Eio.Stream.add release ();
  expect_autonomous_ran
    "the waiting autonomous turn"
    (within ~clock "the waiting autonomous turn" (fun () -> Eio.Stream.take autonomous));
  check string "the queued message runs after the autonomous turn" "kmsg-second"
    (next_started ~clock started);
  Eio.Stream.add release ();
  ignore (await_terminal owner (operation_id "kmsg-second") 1_000);
  check (list string) "the lines alternate"
    [ "chat:kmsg-first"; "autonomous"; "chat:kmsg-second" ]
    (List.rev !order)
;;

(* A maintenance run belongs to neither line, so it leaves the last line as
   it was. After a chat turn and a maintenance run, a message and an
   autonomous request that both wait give the slot to the autonomous line.
   Starting from chat tells this apart from a maintenance run that forgets
   the last line: with no last line, chat would go first. *)
let test_maintenance_keeps_the_last_line () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let order = ref [] in
  let started = Eio.Stream.create 4 and release = Eio.Stream.create 4 in
  let owner = start_alternation_owner ~sw ~order ~started ~release "slot-maintenance" in
  submit_message owner "kmsg-first";
  check string "the first message takes the free slot" "kmsg-first" (next_started ~clock started);
  Eio.Stream.add release ();
  ignore (await_terminal owner (operation_id "kmsg-first") 1_000);
  let maintenance_started, resolve_maintenance_started = Eio.Promise.create () in
  let release_maintenance, resolve_release_maintenance = Eio.Promise.create () in
  let maintenance = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      maintenance
      (Keeper_owner.run_maintenance_if_idle owner (fun () ->
         Eio.Promise.resolve resolve_maintenance_started ();
         Eio.Promise.await release_maintenance)));
  within ~clock "the maintenance run" (fun () -> Eio.Promise.await maintenance_started);
  submit_message owner "kmsg-second";
  let autonomous = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      autonomous
      (Keeper_owner.run_autonomous_turn owner (fun () -> order := "autonomous" :: !order)));
  await_request_kept owner;
  Eio.Promise.resolve resolve_release_maintenance ();
  (match within ~clock "the maintenance result" (fun () -> Eio.Stream.take maintenance) with
   | Ok (`Ran ()) -> ()
   | Ok (`Busy block) -> fail ("maintenance was sent away: " ^ Keeper_turn_slot.autonomous_block_to_string block)
   | Error error -> fail (Keeper_owner_error.error_to_string error));
  expect_autonomous_ran
    "the waiting autonomous turn"
    (within ~clock "the waiting autonomous turn" (fun () -> Eio.Stream.take autonomous));
  check string "the message runs after the autonomous turn" "kmsg-second"
    (next_started ~clock started);
  Eio.Stream.add release ();
  ignore (await_terminal owner (operation_id "kmsg-second") 1_000);
  check (list string) "maintenance did not reset whose turn it is"
    [ "chat:kmsg-first"; "autonomous"; "chat:kmsg-second" ]
    (List.rev !order)
;;

(* An autonomous turn that admits nothing is still its line's turn. After a
   chat turn and such an autonomous turn, a message and a second autonomous
   request that both wait give the slot to chat. Starting from chat tells
   this apart from an empty turn left uncounted: chat would stay the last
   line and the second request would go first. *)
let test_autonomous_turn_that_admits_nothing_is_still_its_lines_turn () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let order = ref [] in
  let started = Eio.Stream.create 4 and release = Eio.Stream.create 4 in
  let owner = start_alternation_owner ~sw ~order ~started ~release "slot-empty-turn" in
  submit_message owner "kmsg-first";
  check string "the first message takes the free slot" "kmsg-first" (next_started ~clock started);
  let empty_started, resolve_empty_started = Eio.Promise.create () in
  let release_empty, resolve_release_empty = Eio.Promise.create () in
  let empty = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      empty
      (Keeper_owner.run_autonomous_turn owner (fun () ->
         order := "autonomous:empty" :: !order;
         Eio.Promise.resolve resolve_empty_started ();
         Eio.Promise.await release_empty)));
  await_request_kept owner;
  Eio.Stream.add release ();
  within ~clock "the autonomous turn with nothing to admit" (fun () ->
    Eio.Promise.await empty_started);
  submit_message owner "kmsg-second";
  let second = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      second
      (Keeper_owner.run_autonomous_turn owner (fun () -> order := "autonomous:second" :: !order)));
  await_request_kept owner;
  Eio.Promise.resolve resolve_release_empty ();
  expect_autonomous_ran
    "the autonomous turn with nothing to admit"
    (within ~clock "the empty turn's result" (fun () -> Eio.Stream.take empty));
  check string "the message takes the slot after the empty autonomous turn" "kmsg-second"
    (next_started ~clock started);
  Eio.Stream.add release ();
  expect_autonomous_ran
    "the second autonomous turn"
    (within ~clock "the second autonomous turn" (fun () -> Eio.Stream.take second));
  check (list string) "neither line takes two turns in a row"
    [ "chat:kmsg-first"; "autonomous:empty"; "chat:kmsg-second"; "autonomous:second" ]
    (List.rev !order)
;;

(* The Owner holds a waiting offer, so it also answers it: a shutdown
   reservation reaches the offer at once instead of after the running turn. *)
let test_held_autonomous_offer_hears_a_shutdown_reservation () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let order = ref [] in
  let started = Eio.Stream.create 4 and release = Eio.Stream.create 4 in
  let owner = start_alternation_owner ~sw ~order ~started ~release "slot-shutdown" in
  submit_message owner "kmsg-held";
  ignore (next_started ~clock started);
  let autonomous = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      autonomous
      (Keeper_owner.run_autonomous_turn owner (fun () ->
         fail "an autonomous turn started under a shutdown reservation")));
  await_request_kept owner;
  let shutdown_id = Keeper_shutdown_types.Operation_id.generate () in
  ignore (owner_ok (Keeper_owner.begin_shutdown owner ~operation_id:shutdown_id));
  (match within ~clock "the offer's answer" (fun () -> Eio.Stream.take autonomous) with
   | Ok (`Busy (Keeper_turn_slot.Shutdown_requested reserved)) ->
     check bool "the offer names the reservation" true
       (Keeper_shutdown_types.Operation_id.equal reserved shutdown_id)
   | Ok (`Busy block) -> fail ("the offer heard the wrong block: " ^ Keeper_turn_slot.autonomous_block_to_string block)
   | Ok (`Ran ()) -> fail "the offer ran under a shutdown reservation"
   | Ok `Interrupted -> fail "nothing interrupted the offer"
   | Error error -> fail (Keeper_owner_error.error_to_string error));
  (match Keeper_owner.turn_in_flight owner with
   | Some { lane = Keeper_turn_slot.Chat_operation; _ } -> ()
   | Some _ | None -> fail "the reservation ended the running chat turn");
  Eio.Stream.add release ()
;;

(* A cancelled caller withdraws its offer: the Owner does not start a turn
   that nobody waits for, and the slot goes to the next message. *)
let test_cancelled_autonomous_offer_never_starts () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let order = ref [] in
  let started = Eio.Stream.create 4 and release = Eio.Stream.create 4 in
  let owner = start_alternation_owner ~sw ~order ~started ~release "slot-withdrawn" in
  submit_message owner "kmsg-first";
  ignore (next_started ~clock started);
  (try
     Eio.Switch.run (fun offer_sw ->
       Eio.Fiber.fork ~sw:offer_sw (fun () ->
         ignore
           (Keeper_owner.run_autonomous_turn owner (fun () ->
              order := "autonomous" :: !order)));
       await_request_kept owner;
       Eio.Switch.fail offer_sw Exit)
   with
   | Exit -> ());
  submit_message owner "kmsg-second";
  Eio.Stream.add release ();
  check string "the next message takes the slot" "kmsg-second" (next_started ~clock started);
  Eio.Stream.add release ();
  ignore (await_terminal owner (operation_id "kmsg-second") 1_000);
  check (list string) "the withdrawn turn never ran"
    [ "chat:kmsg-first"; "chat:kmsg-second" ]
    (List.rev !order)
;;

(* #46120. An operator who runs a message next chooses the next turn. With an
   autonomous offer parked behind the running chat turn, the lines alternate
   and the freed slot would go to the autonomous turn. A run-next, or a
   message that interrupts the running turn, gives it to chat instead. The
   choice lasts one chat turn: the parked turn takes the slot after it, ahead
   of a message queued in the meantime. *)
let operator_next_turn_goes_to_chat name run_next =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let order = ref [] in
  let started = Eio.Stream.create 4 and release = Eio.Stream.create 4 in
  let owner = start_alternation_owner ~sw ~order ~started ~release name in
  submit_message owner "kmsg-running";
  check string "the first message takes the free slot" "kmsg-running"
    (next_started ~clock started);
  let autonomous = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      autonomous
      (Keeper_owner.run_autonomous_turn owner (fun () ->
         order := "autonomous" :: !order)));
  await_request_kept owner;
  run_next owner (Keeper_turn_slot.Observed_turn { interrupt_token = observed_token owner });
  check string "the operator's message takes the next turn" "kmsg-operator"
    (next_started ~clock started);
  check (list string) "the parked autonomous turn has not run yet"
    [ "chat:kmsg-running"; "chat:kmsg-operator" ]
    (List.rev !order);
  submit_message owner "kmsg-after";
  Eio.Stream.add release ();
  expect_autonomous_ran
    "the parked autonomous turn"
    (within ~clock "the parked autonomous turn" (fun () -> Eio.Stream.take autonomous));
  check string "the message queued meanwhile runs after the parked turn" "kmsg-after"
    (next_started ~clock started);
  Eio.Stream.add release ();
  ignore (await_terminal owner (operation_id "kmsg-after") 1_000);
  check (list string) "the lines alternate again after the operator's turn"
    [ "chat:kmsg-running"; "chat:kmsg-operator"; "autonomous"; "chat:kmsg-after" ]
    (List.rev !order)
;;

let test_run_next_revokes_an_unspent_claim () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let started, start = Eio.Promise.create () in
  let after_interrupt, resume = Eio.Promise.create () in
  let attempted, record_attempt = Eio.Promise.create () in
  let first = ref true and order = ref [] in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    if !first then (
      first := false;
      Eio.Cancel.protect (fun () ->
        Eio.Promise.resolve start ();
        Eio.Promise.await after_interrupt;
        Eio.Promise.resolve record_attempt (claim ()));
      Keeper_operation_runner.Operation_failed {kind=Chat_operation.Turn_cancelled;
        detail="interrupted before claim";issue = None; outcome_ref=None})
    else (
      let row : Chat_operation.t = Option.get (owner_ok (claim ())) in
      order := Chat_operation.Operation_id.to_string row.operation_id :: !order;
      Keeper_operation_runner.Operation_succeeded {outcome_ref="live-chat-child"})
  in
  let name = "slot-revoke" in
  let owner = start_owner_with_executor ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:(Some execute) ~keeper_name:name
      ~initial_meta:(Some (make_meta name)) () |> owner_ok in
  submit_message owner "kmsg-previous";
  within ~clock "first child starts" (fun () -> Eio.Promise.await started);
  let observed = Keeper_turn_slot.Observed_turn {interrupt_token=observed_token owner} in
  submit_message owner "kmsg-promoted";
  (match owner_ok (Keeper_owner.run_next_operation owner
                    ~operation_id:(operation_id "kmsg-promoted") ~observed:(Some observed)) with
   | Keeper_turn_slot.Run_next_applied {signalled=true;interrupt_error=None} -> ()
   | Keeper_turn_slot.Run_next_applied _ | Keeper_turn_slot.Run_next_paused -> fail "run-next failed to signal");
  Eio.Promise.resolve resume ();
  let retired = within ~clock "protected request answered" (fun () -> Eio.Promise.await attempted) in
  check bool "a signalled executor cannot take the promoted operation" true
    (owner_ok retired = None);
  ignore (await_terminal owner (operation_id "kmsg-previous") 1_000);
  check (list string) "live children receive the priority and the original"
    ["kmsg-promoted";"kmsg-previous"] (List.rev !order)
;;

(* The first executor has returned, but its adapter is still releasing.
   A second ordinary chat must wait for that switch to finish. *)
let test_next_chat_waits_for_child_release () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let releasing, mark_releasing = Eio.Promise.create () in
  let finish, allow_finish = Eio.Promise.create () in
  let settled, mark_settled = Eio.Promise.create () in
  let released = ref false and second_started = ref None in
  let first = "kmsg-release-first" and second = "kmsg-release-second" in
  let execute ~sw:child_sw ~keeper_name:_ ~claim =
    let after_release = !released in
    let operation : Chat_operation.t = claim () |> owner_ok |> Option.get in
    let id = Chat_operation.Operation_id.to_string operation.operation_id in
    if String.equal id first then
      Eio.Switch.on_release child_sw (fun () ->
        Eio.Promise.resolve mark_releasing ();
        Eio.Promise.await finish;
        released := true)
    else second_started := Some after_release;
    Keeper_operation_runner.Operation_succeeded { outcome_ref = id }
  in
  let on_execution_settled ~keeper_name:_ ~claimed_operation_id ~operations:_ ~execution =
    if Option.equal Chat_operation.Operation_id.equal claimed_operation_id (Some (operation_id second))
    then Eio.Promise.resolve mark_settled execution
  in
  let name = "chat-release" in
  let owner =
    start_owner_with_executor ~sw ~on_execution_settled
      ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
      ~operation_executor:(Some execute) ~keeper_name:name
      ~initial_meta:(Some (make_meta name)) () |> owner_ok
  in
  submit_message owner first;
  Fun.protect ~finally:(fun () -> Eio.Promise.resolve allow_finish ()) (fun () ->
    Eio.Promise.await releasing;
    submit_message owner second;
    let state id =
      let row = Keeper_owner.exact_operation owner (operation_id id) |> owner_ok |> Option.get in
      row.Chat_operation.state
    in
    match state first, state second with
    | Chat_operation.Running _, Chat_operation.Queued -> ()
    | _ -> fail "the second chat must remain queued while the first adapter releases");
  (match Eio.Promise.await settled with
   | Keeper_operation_runner.Operation_succeeded { outcome_ref } -> check string "the next chat runs" second outcome_ref
   | _ -> fail "the next chat did not finish successfully");
  check (option bool) "child release precedes entry to the next executor" (Some true) !second_started
;;

let test_teardown_cannot_claim_work () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let attempted, record_attempt = Eio.Promise.create () in
  let first = ref true in
  let execute ~sw ~keeper_name:_ ~claim =
    if !first then (
      first := false;
      Eio.Switch.on_release sw (fun () -> Eio.Promise.resolve record_attempt (claim ()));
      Keeper_operation_runner.Operation_succeeded {outcome_ref="unclaimed"})
    else (
      ignore (Option.get (owner_ok (claim ())));
      Keeper_operation_runner.Operation_succeeded {outcome_ref="claimed"})
  in
  let name = "teardown-claim" in
  let owner = start_owner_with_executor ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:(Some execute) ~keeper_name:name
      ~initial_meta:(Some (make_meta name)) () |> owner_ok in
  submit_message owner "kmsg-teardown";
  let result = within ~clock:env#clock "release hook" (fun () -> Eio.Promise.await attempted) in
  check bool "returning without a claim closes it before release" true (owner_ok result = None);
  match (await_terminal owner (operation_id "kmsg-teardown") 1_000).state with
  | Chat_operation.Succeeded {outcome_ref;_} -> check string "live execution" "claimed" outcome_ref
  | Chat_operation.Queued | Running _ | Failed _ | Cancelled _ -> fail "live executor did not finish"
;;

let test_run_next_gives_chat_the_next_turn () =
  operator_next_turn_goes_to_chat "slot-run-next" (fun owner target ->
    submit_message owner "kmsg-operator";
    match
      owner_ok
        (Keeper_owner.run_next_operation
           owner
           ~operation_id:(operation_id "kmsg-operator")
           ~observed:(Some target))
    with
    | Keeper_turn_slot.Run_next_applied { signalled = true; interrupt_error = None } -> ()
    | Keeper_turn_slot.Run_next_applied _ -> fail "run-next did not interrupt the running turn"
    | Keeper_turn_slot.Run_next_paused -> fail "run-next was refused without an operator pause")
;;

let test_interrupting_message_gives_chat_the_next_turn () =
  operator_next_turn_goes_to_chat "slot-interrupting-message" (fun owner target ->
    let _, receipt =
      owner_ok
        (Keeper_owner.submit_interactive_operation
           owner
           ~operation_id:(operation_id "kmsg-operator")
           ~source:operation_source
           ~input:(operation_input "kmsg-operator")
           ~intent:{ control_token = Keeper_owner.chat_control_token owner; target = Some target })
    in
    check bool "the message is applied and interrupts the running turn" true
      (receipt.outcome = Keeper_turn_slot.Applied
       && receipt.interrupt = Some Keeper_turn_slot.Operation_interrupt_signalled))
;;

(* A message that interrupts nothing only joins the queue, so the lines keep
   alternating: the parked autonomous turn takes the slot when the running
   chat turn ends, and the message runs after it. [target_of] is the message's
   interrupt target: none (Enter), or the queued message itself, as the
   dashboard's Steer sends it. *)
let message_that_interrupts_nothing_keeps_alternation name target_of =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let order = ref [] in
  let started = Eio.Stream.create 4 and release = Eio.Stream.create 4 in
  let owner = start_alternation_owner ~sw ~order ~started ~release name in
  submit_message owner "kmsg-running";
  check string "the first message takes the free slot" "kmsg-running"
    (next_started ~clock started);
  let autonomous = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      autonomous
      (Keeper_owner.run_autonomous_turn owner (fun () ->
         order := "autonomous" :: !order)));
  await_request_kept owner;
  let queued = operation_id "kmsg-queued" in
  let _, receipt =
    owner_ok
      (Keeper_owner.submit_interactive_operation
         owner
         ~operation_id:queued
         ~source:operation_source
         ~input:(operation_input "kmsg-queued")
         ~intent:{ control_token = Keeper_owner.chat_control_token owner; target = target_of queued })
  in
  (* A named target that is not the running turn comes back as skipped,
     so the client can say why nothing was cut; no target, no report. *)
  let named = Option.is_some (target_of queued) in
  check bool "the message is applied without interrupting" true
    (receipt.outcome = Keeper_turn_slot.Applied
     && (match receipt.interrupt with
         | None -> not named
         | Some (Keeper_turn_slot.Operation_not_current _) -> named
         | Some
             ( Keeper_turn_slot.Operation_interrupt_signalled | Keeper_turn_slot.Operation_settling
             | Keeper_turn_slot.Operation_maintenance_running
             | Keeper_turn_slot.Operation_slot_held_by_autonomous_turn
             | Keeper_turn_slot.Operation_interrupt_failed _ ) -> false));
  Eio.Stream.add release ();
  expect_autonomous_ran
    "the parked autonomous turn"
    (within ~clock "the parked autonomous turn" (fun () -> Eio.Stream.take autonomous));
  check string "the message runs after the parked turn" "kmsg-queued"
    (next_started ~clock started);
  Eio.Stream.add release ();
  ignore (await_terminal owner queued 1_000);
  check (list string) "the lines keep alternating"
    [ "chat:kmsg-running"; "autonomous"; "chat:kmsg-queued" ]
    (List.rev !order)
;;

let test_message_without_target_keeps_alternation () =
  message_that_interrupts_nothing_keeps_alternation "slot-enter" (fun _ -> None)
;;

let test_message_naming_itself_keeps_alternation () =
  message_that_interrupts_nothing_keeps_alternation "slot-self-steer" (fun queued ->
    Some (Keeper_turn_slot.Direct_operation queued))
;;

(* A request the Owner keeps behind a busy slot hears an operator pause at
   once, while the running chat turn goes on. *)
let test_kept_request_hears_an_operator_pause () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let order = ref [] in
  let started = Eio.Stream.create 4 and release = Eio.Stream.create 4 in
  let owner = start_alternation_owner ~sw ~order ~started ~release "slot-pause" in
  submit_message owner "kmsg-held";
  ignore (next_started ~clock started);
  let autonomous = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      autonomous
      (Keeper_owner.run_autonomous_turn owner (fun () ->
         fail "an autonomous turn started under an operator pause")));
  await_request_kept owner;
  ignore (owner_ok (Keeper_owner.apply_meta owner
    (Pause { reason = Keeper_latched_reason.Operator_paused { operator_actor = Directive }; updated_at = "manual" })));
  (match within ~clock "the request's answer" (fun () -> Eio.Stream.take autonomous) with
   | Ok (`Busy Keeper_turn_slot.Admission_paused) -> ()
   | Ok (`Busy block) -> fail ("the request heard the wrong block: " ^ Keeper_turn_slot.autonomous_block_to_string block)
   | Ok (`Ran ()) -> fail "the request ran under an operator pause"
   | Ok `Interrupted -> fail "nothing interrupted the request"
   | Error error -> fail (Keeper_owner_error.error_to_string error));
  (match Keeper_owner.turn_in_flight owner with
   | Some { lane = Keeper_turn_slot.Chat_operation; _ } -> ()
   | Some _ | None -> fail "the pause ended the running chat turn");
  Eio.Stream.add release ()
;;

(* A kept request hears that the Owner is stopping as soon as the stop
   begins, before the running turn has ended. *)
let test_kept_request_hears_the_owner_stopping () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let order = ref [] in
  let started = Eio.Stream.create 4 and release = Eio.Stream.create 4 in
  let owner = start_alternation_owner ~sw ~order ~started ~release "slot-stopping" in
  submit_message owner "kmsg-held";
  ignore (next_started ~clock started);
  let autonomous = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      autonomous
      (Keeper_owner.run_autonomous_turn owner (fun () ->
         fail "an autonomous turn started on a stopping Owner")));
  await_request_kept owner;
  let stopped = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () -> Eio.Stream.add stopped (Keeper_owner.begin_stopping owner));
  (match within ~clock "the request's answer" (fun () -> Eio.Stream.take autonomous) with
   | Error Keeper_owner_error.Owner_stopping -> ()
   | Error error -> fail ("the request heard the wrong error: " ^ Keeper_owner_error.error_to_string error)
   | Ok (`Busy block) -> fail ("the request heard a block: " ^ Keeper_turn_slot.autonomous_block_to_string block)
   | Ok (`Ran ()) -> fail "the request ran on a stopping Owner"
   | Ok `Interrupted -> fail "nothing interrupted the request");
  match within ~clock "the stop" (fun () -> Eio.Stream.take stopped) with
  | Ok () -> ()
  | Error error -> fail ("the stop failed: " ^ Keeper_owner_error.error_to_string error)
;;

(* RFC a-keeper-takes-every-waiting-message-in-one-turn 4.1-3: the chores
   clock keeps its rounds while the event line requester waits for its
   turn, and stops with the requester. *)
let test_chores_clock_runs_while_the_request_waits () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let order = ref [] in
  let started = Eio.Stream.create 4 and release = Eio.Stream.create 4 in
  let owner = start_alternation_owner ~sw ~order ~started ~release "chores-clock" in
  submit_message owner "kmsg-held";
  ignore (next_started ~clock started);
  let rounds = ref 0 in
  let three_rounds, resolve_three_rounds = Eio.Promise.create () in
  let chores () =
    incr rounds;
    if !rounds = 3 then Eio.Promise.resolve resolve_three_rounds ()
  in
  let requested = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      requested
      (Keeper_heartbeat_chores_clock.alongside
         ~clock
         ~interval_sec:(fun () -> 0.001)
         ~stop:(Atomic.make false)
         ~chores
         (fun () ->
            Keeper_owner.run_autonomous_turn owner (fun () -> order := "autonomous" :: !order))));
  within ~clock "three chores rounds while the request waits" (fun () ->
    Eio.Promise.await three_rounds);
  check (list string) "the request is still waiting" [ "chat:kmsg-held" ] (List.rev !order);
  Eio.Stream.add release ();
  expect_autonomous_ran
    "the waiting request"
    (within ~clock "the waiting request" (fun () -> Eio.Stream.take requested));
  let rounds_at_return = !rounds in
  Eio.Time.sleep clock 0.01;
  check int "the chores clock stops with the requester" rounds_at_return !rounds
;;

(* Either fiber of the pair ends the other: an exception the chores do not
   recover from ends the requester, and a crash the requester raises stops
   the chores clock. Both reach the lane. *)
let test_chores_clock_and_requester_end_together () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let never, _ = Eio.Promise.create () in
  (match
     Keeper_heartbeat_chores_clock.alongside
       ~clock
       ~interval_sec:(fun () -> 0.001)
       ~stop:(Atomic.make false)
       ~chores:(fun () -> failwith "chores broke")
       (fun () -> Eio.Promise.await never)
   with
   | () -> fail "the requester outlived a broken chores clock"
   | exception Failure message -> check string "the chores exception reaches the lane" "chores broke" message);
  let rounds = ref 0 in
  (match
     Keeper_heartbeat_chores_clock.alongside
       ~clock
       ~interval_sec:(fun () -> 0.001)
       ~stop:(Atomic.make false)
       ~chores:(fun () -> incr rounds)
       (fun () ->
          Eio.Time.sleep clock 0.005;
          raise Keeper_registry.Keeper_fiber_crash)
   with
   | () -> fail "the requester's crash did not reach the lane"
   | exception Keeper_registry.Keeper_fiber_crash -> ());
  let rounds_at_crash = !rounds in
  Eio.Time.sleep clock 0.01;
  check int "the crash stops the chores clock" rounds_at_crash !rounds
;;

let suites =
  [ ( "the turn slot"
    , [ test_case
            "chat lane holder blocks autonomous admission"
            `Quick
            test_chat_lane_holder_blocks_autonomous_admission
      ; test_case
            "waiting autonomous turn takes the slot after one chat turn"
            `Quick
            test_waiting_autonomous_turn_takes_the_slot_after_one_chat_turn
      ; test_case
            "autonomous turn that admits nothing is still its line's turn"
            `Quick
            test_autonomous_turn_that_admits_nothing_is_still_its_lines_turn
      ; test_case
            "maintenance keeps the last line"
            `Quick
            test_maintenance_keeps_the_last_line
      ; test_case
            "kept request hears an operator pause"
            `Quick
            test_kept_request_hears_an_operator_pause
      ; test_case
            "kept request hears the owner stopping"
            `Quick
            test_kept_request_hears_the_owner_stopping
      ; test_case
            "chores clock runs while the request waits"
            `Quick
            test_chores_clock_runs_while_the_request_waits
      ; test_case
            "chores clock and requester end together"
            `Quick
            test_chores_clock_and_requester_end_together
      ; test_case
            "held autonomous offer hears a shutdown reservation"
            `Quick
            test_held_autonomous_offer_hears_a_shutdown_reservation
      ; test_case
            "cancelled autonomous offer never starts"
            `Quick
            test_cancelled_autonomous_offer_never_starts
      ; test_case
            "run-next gives chat the next turn"
            `Quick
            test_run_next_gives_chat_the_next_turn
      ; test_case "run-next revokes a protected claim before signaling" `Quick
            test_run_next_revokes_an_unspent_claim
      ; test_case "a second chat waits for the first child switch to release" `Quick
            test_next_chat_waits_for_child_release
      ; test_case "switch teardown cannot claim an operation" `Quick
            test_teardown_cannot_claim_work
      ; test_case
            "interrupting message gives chat the next turn"
            `Quick
            test_interrupting_message_gives_chat_the_next_turn
      ; test_case
            "message without a target keeps alternation"
            `Quick
            test_message_without_target_keeps_alternation
      ; test_case
            "message naming itself keeps alternation"
            `Quick
            test_message_naming_itself_keeps_alternation
      ; test_case "a retired chat child cannot claim a later slot" `Quick
            (fun () -> test_only_current_chat_child_can_claim true)
      ; test_case "a manual claim cannot bypass a selected chat child" `Quick
            (fun () -> test_only_current_chat_child_can_claim false)
      ; test_case
            "Keeper owners do not cross-block"
            `Quick
            test_keeper_owners_do_not_cross_block
      ; test_case
            "Owner linearizes autonomous and chat children"
            `Quick
            test_owner_linearizes_autonomous_and_chat_children
      ; test_case
            "unready chat queue does not block autonomous"
            `Quick
            test_unready_chat_queue_does_not_block_autonomous
      ; test_case
            "distinct Owner autonomous children do not cross-block"
            `Quick
            test_autonomous_children_of_distinct_owners_do_not_cross_block
      ] )
  ]

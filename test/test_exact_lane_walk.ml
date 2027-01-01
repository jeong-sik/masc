(* The exact lane walker (RFC exact-lane-walks-one-slot-list sections 3.3,
   3.5 and 3.6) over fake slots. Each slot's seats come from a scheduler the
   test owns, and its visit answers what the test scripted. *)

open Alcotest
open Masc
module Walk = Exact_lane_walk
module Provider_admission = Llm_provider.Provider_admission
module Slot_scheduler = Llm_provider.Slot_scheduler

type outcome =
  | Answers
  | Fails of { rests : bool }
  | Stops

type slot =
  { id : string
  ; kind : Walk.kind
  ; seats : Walk.seats
  ; outcome : outcome
  ; backpressure : Runtime_candidate_backpressure.candidate option
  ; quota_scope : Runtime_quota_window.scope option
  }

let make ?backpressure ?quota_scope id kind seats outcome =
  { id; kind; seats; outcome; backpressure; quota_scope }
;;

(* An account that refused for its balance and stated no reset. The order
   rests its slot on a rest MASC chose and does not hold it, as it rested
   the out-of-credit slot that sent this walk to a free seat ahead of busy
   ones. Each test names its own account, so the rests stay apart. *)
let spent_account name =
  let scope = Runtime_quota_window.scope_of_key_file ("/exact-lane-walk-test/" ^ name) in
  Runtime_quota_window.note_observed_exhausted
    ~scope
    ~source:Runtime_quota_window.Payment_refused;
  scope
;;
let scheduler () = Slot_scheduler.create ~max_slots:1 ~priority_run_limit:None

let taken_elsewhere () =
  let scheduler = scheduler () in
  check bool "the only seat is taken outside the walk" true (Slot_scheduler.try_acquire scheduler);
  scheduler
;;

let seats_of scheduler =
  Walk.Seats_of
    (Provider_admission.Scheduler_seats
       { scheduler; admission_class = Llm_provider.Admission_class.Standard })
;;

let active scheduler = (Slot_scheduler.snapshot scheduler).Slot_scheduler.active
let queued scheduler = (Slot_scheduler.snapshot scheduler).Slot_scheduler.queue_length

(* Each visit is noted with whether it held a seat. *)
let visit visited slot seat =
  visited := !visited @ [ slot.id, Option.is_some seat ];
  match slot.outcome with
  | Answers -> Walk.Answer slot.id
  | Fails { rests } -> Walk.Advance (slot.id, rests)
  | Stops -> Walk.Stop slot.id
;;

let walk ?await_stop ?on_wait ?on_wait_end ?(now = Unix.gettimeofday) ?(on_failed = fun ~failed:_ -> Ok ())
      ?(on_advance = fun ~failed:_ ~next:_ -> Ok ()) ?(on_pass = fun _ -> ()) visited slots =
  Walk.walk
    ?await_stop
    ?on_wait
    ?on_wait_end
    ~now
    ~quota_scope_of:(fun slot -> slot.quota_scope)
    ~candidate_backpressure_of:(fun slot -> slot.backpressure)
    ~seats:(fun slot -> slot.seats)
    ~visit:(visit visited)
    ~on_failed
    ~on_advance
    ~on_pass
    ~rests:(fun ((_ : string), rests) -> rests)
    slots
;;

let ruled_out_name = function
  | Walk.Held { slot; until = _ } -> "held " ^ slot.id
  | Walk.Failed { slot; failure = _ } -> "failed " ^ slot.id
;;

let ruled_out_names passed = List.map ruled_out_name passed

let passed_names passed =
  List.map
    (function
      | Walk.Ruled_out slot -> ruled_out_name slot
      | Walk.Seats_full slot -> "full " ^ slot.id)
    passed
;;

let answered = function
  | Walk.Answered { slot; value = _; passed } -> slot.id, passed_names passed
  | Walk.Exhausted { passed; standing = _ } ->
    failf "the walk was exhausted: %s" (String.concat ", " (ruled_out_names passed))
  | Walk.Stopped { slot; stop = _; passed = _ } -> failf "the walk stopped at %s" slot.id
;;

let visits = list (pair string bool)

let test_a_full_slot_is_passed_for_a_free_slot_of_the_other_kind () =
  let busy = taken_elsewhere () in
  let free = scheduler () in
  let visited = ref [] in
  let called, passed =
    answered
      (walk visited [ make "h1" Walk.Http (seats_of busy) Answers
                    ; make "c1" Walk.Cli (seats_of free) Answers ])
  in
  check string "the free CLI slot answered" "c1" called;
  check (list string) "the full HTTP slot was passed" [ "full h1" ] passed;
  check visits "only the free slot was visited, holding a seat" [ "c1", true ] !visited;
  check int "the seat went back when the visit ended" 0 (active free);
  check int "the full slot's seat was not touched" 1 (active busy);
  check int "nothing waits on the full slot" 0 (queued busy)
;;

(* A pass is heard when it happens: a failed slot after its visit, and the
   full slot once the walk ended on the slot called in its place. Each pass
   is noted with the number of visits made by then. *)
let test_each_pass_is_heard_when_it_happens () =
  let busy = taken_elsewhere () in
  let visited = ref [] in
  let heard = ref [] in
  let on_pass passed =
    heard := !heard @ List.map (fun name -> name, List.length !visited) (passed_names [ passed ])
  in
  let called, passed =
    answered
      (walk ~on_pass visited
         [ make "h1" Walk.Http (seats_of busy) Answers
         ; make "c1" Walk.Cli (seats_of (scheduler ())) (Fails { rests = false })
         ; make "c2" Walk.Cli (seats_of (scheduler ())) Answers
         ])
  in
  check string "the second free slot answered" "c2" called;
  check (list (pair string int)) "each pass when it happened"
    [ "failed c1", 1; "full h1", 2 ] !heard;
  check (list string) "in the order of the passes" (List.map fst !heard) passed
;;

let test_a_failed_slot_moves_on_and_the_move_is_recorded () =
  let visited = ref [] in
  let moves = ref [] in
  let on_advance ~failed:(failed_id, (_ : bool)) ~next =
    moves := !moves @ [ failed_id, next.id ];
    Ok ()
  in
  let called, passed =
    answered
      (walk ~on_advance visited
         [ make "h1" Walk.Http (seats_of (scheduler ())) (Fails { rests = false })
         ; make "c1" Walk.Cli (seats_of (scheduler ())) Answers
         ])
  in
  check string "the next slot answered" "c1" called;
  check (list string) "the failed slot is passed" [ "failed h1" ] passed;
  check visits "both were visited in order" [ "h1", true; "c1", true ] !visited;
  check (list (pair string string)) "the move names the failure and the next slot"
    [ "h1", "c1" ] !moves
;;

let test_a_refused_move_stops_before_the_next_slot_and_returns_its_seat () =
  let next_seats = scheduler () in
  let visited = ref [] in
  let on_advance ~failed:_ ~next:_ = Error "the move was not recorded" in
  (match
     walk ~on_advance visited
       [ make "h1" Walk.Http (seats_of (scheduler ())) (Fails { rests = false })
       ; make "c1" Walk.Cli (seats_of next_seats) Answers
       ]
   with
   | Walk.Stopped { slot; stop; passed } ->
     check string "the walk stopped at the next slot" "c1" slot.id;
     check string "with the refusal" "the move was not recorded" stop;
     check (list string) "after the failed slot" [ "failed h1" ] (passed_names passed)
   | Walk.Answered _ | Walk.Exhausted _ -> fail "a refused move did not stop the walk");
  check visits "the next slot was not visited" [ "h1", true ] !visited;
  check int "its seat went back" 0 (active next_seats)
;;

let test_the_failure_that_leaves_no_slot_is_not_heard () =
  let heard = ref [] in
  let on_failed ~failed:(id, (_ : bool)) =
    heard := !heard @ [ id ];
    Ok ()
  in
  (match
     walk ~on_failed (ref [])
       [ make "h1" Walk.Http (seats_of (scheduler ())) (Fails { rests = false })
       ; make "c1" Walk.Cli (seats_of (scheduler ())) (Fails { rests = false })
       ]
   with
   | Walk.Exhausted { passed; standing = _ } ->
     check (list string) "both failed" [ "failed h1"; "failed c1" ] (ruled_out_names passed)
   | Walk.Answered _ | Walk.Stopped _ -> fail "the walk was meant to be exhausted");
  check (list string) "only the first left a slot" [ "h1" ] !heard
;;

let test_a_refused_failure_stops_at_the_failed_slot () =
  let busy = taken_elsewhere () and called = scheduler () and later = scheduler () in
  let visited = ref [] in
  (match
     walk
       ~on_failed:(fun ~failed:_ -> Error "the end of the call was not recorded")
       ~on_advance:(fun ~failed:_ ~next:_ -> fail "the walk moved on")
       visited
       [ make "h1" Walk.Http (seats_of busy) Answers
       ; make "c1" Walk.Cli (seats_of called) (Fails { rests = false })
       ; make "c2" Walk.Cli (seats_of later) Answers
       ]
   with
   | Walk.Stopped { slot; stop; passed } ->
     check string "the walk stopped at the slot that failed" "c1" slot.id;
     check string "with the refusal" "the end of the call was not recorded" stop;
     check (list string) "the busy slot ahead of it is given up" [ "full h1" ] (passed_names passed)
   | Walk.Answered _ | Walk.Exhausted _ -> fail "a refused failure did not stop the walk");
  check visits "no later slot was visited" [ "c1", true ] !visited;
  check int "its seat went back" 0 (active called);
  check int "the next seat was not taken" 0 (active later);
  check int "nothing waits on the busy slot" 0 (queued busy)
;;

let test_a_stopping_visit_ends_the_walk () =
  let stopping = scheduler () in
  let visited = ref [] in
  (match
     walk visited
       [ make "h1" Walk.Http (seats_of stopping) Stops
       ; make "c1" Walk.Cli (seats_of (scheduler ())) Answers
       ]
   with
   | Walk.Stopped { slot; stop = _; passed } ->
     check string "the walk stopped where the visit stopped" "h1" slot.id;
     check (list string) "nothing was passed" [] (passed_names passed)
   | Walk.Answered _ | Walk.Exhausted _ -> fail "a stopping visit did not end the walk");
  check visits "no later slot was visited" [ "h1", true ] !visited;
  check int "the seat went back" 0 (active stopping)
;;

(* A slot refused before its seat sends nothing, so the walk visits it
   without waiting behind a full slot ahead of it. It does not pass that
   slot: the free seat after it is what passes the full slot. *)
let test_a_refused_slot_is_visited_when_the_walk_reaches_it () =
  let busy = taken_elsewhere () in
  let visited = ref [] in
  let called, passed =
    answered
      (walk visited
         [ make "h1" Walk.Http (seats_of busy) Answers
         ; make "h2" Walk.Http Walk.Refused_before_seat (Fails { rests = false })
         ; make "c1" Walk.Cli (seats_of (scheduler ())) Answers
         ])
  in
  check string "the slot after it answered" "c1" called;
  check (list string) "the refused slot, then the full one the free seat passed"
    [ "failed h2"; "full h1" ] passed;
  check visits "the refused slot was visited without a seat" [ "h2", false; "c1", true ]
    !visited;
  check int "nothing waits on the full slot" 0 (queued busy)
;;

let rec await_queued scheduler =
  if queued scheduler > 0
  then ()
  else (
    Eio.Fiber.yield ();
    await_queued scheduler)
;;

(* Release [scheduler]'s seat once the walk waits on it. A walk that ended
   without waiting is left alone, so its result says what it did. *)
let rec release_when_queued ?(on_release = ignore) scheduler ~ended =
  if queued scheduler > 0
  then (
    on_release ();
    Slot_scheduler.release scheduler)
  else if Option.is_some !ended
  then ()
  else (
    Eio.Fiber.yield ();
    release_when_queued ~on_release scheduler ~ended)
;;

(* A slot refused before its seat passes no busy slot ahead of it. That
   slot was asked nothing, so after the refused one fails the walk waits
   for its seat and calls it. *)
let test_a_refused_slot_does_not_pass_a_busy_slot_as_full () =
  Eio_main.run
  @@ fun _env ->
  let busy = taken_elsewhere () in
  let visited = ref [] in
  let result = ref None in
  Eio.Fiber.both
    (fun () ->
       result
       := Some
            (walk visited
               [ make "a" Walk.Http (seats_of busy) Answers
               ; make "b" Walk.Cli Walk.Refused_before_seat (Fails { rests = false })
               ]))
    (fun () -> release_when_queued busy ~ended:result);
  match !result with
  | None -> fail "the walk did not end"
  | Some result ->
    let called, passed = answered result in
    check string "the busy slot answered once its seat freed" "a" called;
    check (list string) "only the refused slot was passed" [ "failed b" ] passed;
    check visits "the refused slot without a seat, then the busy one with its seat"
      [ "b", false; "a", true ] !visited;
    check int "the seat went back" 0 (active busy)
;;

(* Walk [slots] while [busy]'s seat is taken outside the walk, and give the
   seat back once the walk waits for it. *)
let walk_while_busy busy visited slots =
  let result = ref None in
  Eio.Fiber.both
    (fun () -> result := Some (walk visited slots))
    (fun () -> release_when_queued busy ~ended:result);
  match !result with
  | None -> fail "the walk did not end"
  | Some result -> result
;;

(* The healthy slot is busy with another request. The accounts behind it
   refuse at once, so their seats are free and the walk calls them first. The
   busy slot was asked nothing, so the walk then waits for its seat, and does
   not turn to the free slot that MASC rests. *)
let test_a_busy_slot_is_waited_for_after_the_free_ones_failed () =
  Eio_main.run
  @@ fun _env ->
  let busy = taken_elsewhere () in
  let visited = ref [] in
  let called, passed =
    answered
      (walk_while_busy busy visited
         [ make "h1" Walk.Http (seats_of busy) Answers
         ; make "c1" Walk.Cli (seats_of (scheduler ())) (Fails { rests = true })
         ; make "c2" Walk.Cli (seats_of (scheduler ())) (Fails { rests = false })
         ; make
             ~quota_scope:(spent_account "behind-a-busy-slot")
             "r1"
             Walk.Http
             (seats_of (scheduler ()))
             Answers
         ])
  in
  check string "the busy slot answered once its seat freed" "h1" called;
  check (list string) "only the slots that failed were passed" [ "failed c1"; "failed c2" ] passed;
  check visits "each was called once, the busy slot last"
    [ "c1", true; "c2", true; "h1", true ] !visited;
  check int "its seat went back" 0 (active busy)
;;

(* The free slot fails while the busy one's seat is still taken, so the walk
   waits. Its caller has heard by then that the call is over. The move is
   recorded once the seat is there. *)
let test_a_failure_is_heard_before_the_walk_waits () =
  Eio_main.run
  @@ fun _env ->
  let busy = taken_elsewhere () in
  let events = ref [] in
  let note event = events := !events @ [ event ] in
  let on_failed ~failed:(id, (_ : bool)) =
    note (id ^ " failed");
    Ok ()
  in
  let on_advance ~failed:(id, (_ : bool)) ~next =
    note (id ^ " to " ^ next.id);
    Ok ()
  in
  let result = ref None in
  Eio.Fiber.both
    (fun () ->
       result
       := Some
            (walk ~on_failed ~on_advance (ref [])
               [ make "h1" Walk.Http (seats_of busy) Answers
               ; make "c1" Walk.Cli (seats_of (scheduler ())) (Fails { rests = false })
               ]))
    (fun () ->
       release_when_queued busy ~ended:result ~on_release:(fun () -> note "the busy seat freed"));
  match !result with
  | None -> fail "the walk did not end"
  | Some result ->
    let called, passed = answered result in
    check string "the busy slot answered once its seat freed" "h1" called;
    check (list string) "after the slot that failed" [ "failed c1" ] passed;
    check (list string) "the failure was heard before the wait, the move after it"
      [ "c1 failed"; "the busy seat freed"; "c1 to h1" ] !events
;;

let record_wait results result ~elapsed_ms =
  check bool "a completed wait has a finite duration" true
    (Float.is_finite elapsed_ms && elapsed_ms >= 0.);
  results := result :: !results
;;

let test_when_every_slot_is_full_the_first_seat_to_free_is_called () =
  Eio_main.run
  @@ fun _env ->
  let http = taken_elsewhere () in
  let cli = taken_elsewhere () in
  let visited = ref [] in
  let result = ref None in
  let waits = ref [] in
  Eio.Fiber.both
    (fun () ->
       result
       := Some
            (walk ~on_wait_end:(record_wait waits) visited
               [ make "h1" Walk.Http (seats_of http) Answers
               ; make "c1" Walk.Cli (seats_of cli) Answers
               ]))
    (fun () ->
       await_queued http;
       await_queued cli;
       check bool "no result while both lines are pending" true (!waits = []);
       Slot_scheduler.release cli);
  check bool "one wait across HTTP and CLI" true (!waits = [ Walk.Seat_granted ]);
  match !result with
  | None -> fail "the walk did not end"
  | Some result ->
    let called, passed = answered result in
    check string "the slot whose seat freed first answered" "c1" called;
    check (list string) "the slot ahead of it was passed as full" [ "full h1" ] passed;
    check visits "only that slot was visited" [ "c1", true ] !visited;
    check int "its seat went back" 0 (active cli);
    check int "the other wait was withdrawn" 0 (queued http);
    check int "the other seat is still held outside" 1 (active http)
;;

(* The lane's question ends while every slot is full. The walk leaves both
   lines and calls nothing. *)
let test_a_lane_ends_the_wait_for_a_seat () =
  Eio_main.run
  @@ fun _env ->
  let http = taken_elsewhere () in
  let cli = taken_elsewhere () in
  let visited = ref [] in
  let over, end_question = Eio.Promise.create () in
  let waits = ref [] in
  let result = ref None in
  Eio.Fiber.both
    (fun () ->
       result
       := Some
            (walk ~on_wait_end:(record_wait waits)
               ~await_stop:(fun () ->
                 Eio.Promise.await over;
                 "answered elsewhere")
               visited
               [ make "h1" Walk.Http (seats_of http) Answers
               ; make "c1" Walk.Cli (seats_of cli) Answers
               ]))
    (fun () ->
       await_queued http;
       await_queued cli;
       Eio.Promise.resolve end_question ());
  check bool "one withdrawal for both queues" true (!waits = [ Walk.Wait_stopped ]);
  (match !result with
   | Some (Walk.Stopped { slot; stop; passed }) ->
     check string "it stopped at the first slot it waited for" "h1" slot.id;
     check string "with the lane's reason" "answered elsewhere" stop;
     check (list string) "it passed no slot" [] (passed_names passed)
   | Some (Walk.Answered _ | Walk.Exhausted _) | None -> fail "the walk was meant to stop");
  check visits "no slot was visited" [] !visited;
  check int "the walk left the HTTP line" 0 (queued http);
  check int "and the CLI line" 0 (queued cli)
;;

(* The lane has a reason to stop, and a seat is free all the same. The visit
   says what its record holds, so the seat is used and given back. *)
let test_a_free_seat_is_used_whatever_the_lane_awaits () =
  Eio_main.run
  @@ fun _env ->
  let free = scheduler () in
  let visited = ref [] in
  let called, passed =
    answered
      (walk
         ~await_stop:(fun () -> "answered elsewhere")
         ~on_wait:(fun _ -> fail "a free seat does not start a wait")
         ~on_wait_end:(fun _ ~elapsed_ms:_ -> fail "an immediate grant has no wait")
         visited
         [ make "c1" Walk.Cli (seats_of free) Answers ])
  in
  check string "the free slot answered" "c1" called;
  check (list string) "nothing was passed" [] passed;
  check visits "it was visited with its seat" [ "c1", true ] !visited;
  check int "the seat went back" 0 (active free)
;;

(* The rate limit is noted inside Eio, as the walks note it. *)
let test_a_slot_its_provider_holds_is_passed_and_not_called () =
  Eio_main.run
  @@ fun _env ->
  let backpressure =
    Runtime_candidate_backpressure.create_candidate
      ~binding:Runtime_candidate_backpressure.Official_client_binding
  in
  Runtime_candidate_backpressure.note_rate_limit ~candidate:backpressure ~retry_after:(Some 600.);
  let held_seats = scheduler () in
  let visited = ref [] in
  let called, passed =
    answered
      (walk visited
         [ make ~backpressure "h1" Walk.Http (seats_of held_seats) Answers
         ; make "h2" Walk.Http (seats_of (scheduler ())) Answers
         ])
  in
  check string "the next slot answered" "h2" called;
  check (list string) "the held slot was passed" [ "held h1" ] passed;
  check visits "the held slot was not visited" [ "h2", true ] !visited;
  check int "its seat was not taken" 0 (active held_seats)
;;

(* A different request publishes a deadline after this walk has
   queued. The earlier busy position is still a candidate. A move to it
   must cite the original failure, including when the two IDs coincide. *)
let test_a_provider_hold_can_arrive_in_the_queue () =
  Eio_main.run @@ fun _ ->
  let module Pressure = Runtime_candidate_backpressure in
  let pressure = Pressure.create_candidate ~binding:Pressure.Official_client_binding in
  let first = taken_elsewhere () and later = taken_elsewhere () in
  let http = make "shared" Walk.Http (seats_of first) Answers in
  let cli = make ~backpressure:pressure "shared" Walk.Cli (seats_of later) Answers in
  let old = Runtime_quota_window.scope_of_key_file "/exact-lane-walk-test/held-before-wait" in
  let start = Unix.gettimeofday () in
  let initial = make ~quota_scope:old "old" Walk.Http (seats_of later) Answers in
  let visited = ref [] and heard = ref [] and moves = ref [] and result = ref None in
  let on_failed ~failed:(id, _) =
    check string "only the initial call failed" "start" id;
    Runtime_quota_window.note_exhausted ~scope:old
      ~source:Runtime_quota_window.Provider_quota_refused ~resets_at:(start +. 600.);
    Ok ()
  in
  let on_pass event =
    heard := event :: !heard;
    match event with
    | Walk.Ruled_out (Held { slot; until }) when slot == cli ->
      check (float 0.) "the new deadline" (start +. 60.) until;
      check int "released before the hold receipt" 0 (active later);
      Slot_scheduler.release first
    | Walk.Ruled_out (Held _ | Failed _) | Walk.Seats_full _ -> ()
  in
  let on_advance ~failed:(id, _) ~next =
    moves := (id, next == http) :: !moves;
    Ok ()
  in
  Eio.Fiber.both
    (fun () ->
       result := Some (walk ~now:(fun () -> start) ~on_failed ~on_pass ~on_advance visited
         [ make "start" Walk.Http (seats_of (scheduler ())) (Fails { rests = false })
         ; initial; http; cli ]))
    (fun () ->
       release_when_queued later ~ended:result ~on_release:(fun () ->
         Pressure.note_rate_limit_at ~candidate:pressure ~noted_at:start ~retry_after:(Some 60.)));
  (match !result with
   | Some (Walk.Answered { slot; passed; _ }) ->
     check bool "the earlier position survived" true (slot == http);
     check (list string) "each hold is heard once"
       [ "failed start"; "held old"; "held shared" ] (passed_names passed);
     check (list string) "receipt order" (passed_names passed) (passed_names (List.rev !heard))
   | Some (Walk.Exhausted _ | Walk.Stopped _) | None -> fail "no surviving position");
  check visits "no visit to the held position" [ "start", true; "shared", true ] !visited;
  check (list (pair string bool)) "one move to the actual successor" [ "start", true ] !moves;
  List.iter (fun pool ->
    check int "no active seat" 0 (active pool);
    check int "no queued wait" 0 (queued pool)) [ first; later ]
;;

let test_grant_uses_the_provider_time_at_release () =
  Eio_main.run @@ fun _ ->
  let module Quota = Runtime_quota_window in
  let start = Unix.gettimeofday () in
  let until = start +. 60. in
  let run name grant_at dated =
    let scope = Quota.scope_of_key_file ("/exact-lane-walk-test/" ^ name) in
    let pool = taken_elsewhere () and now = ref start in
    let slot = make ~quota_scope:scope name Walk.Http (seats_of pool) Answers in
    let visited = ref [] and result = ref None in
    let on_release () =
      (if dated then
         Quota.note_exhausted ~scope ~source:Quota.Provider_quota_refused ~resets_at:until
       else Quota.note_observed_exhausted ~scope ~source:Quota.Payment_refused);
      now := grant_at
    in
    let waits = ref [] in
    Eio.Fiber.both
      (fun () -> result := Some (walk ~on_wait_end:(record_wait waits) ~now:(fun () -> !now) visited [ slot ]))
      (fun () -> release_when_queued pool ~on_release ~ended:result);
    check bool "the grant ended the wait even if the provider now holds it" true
      (!waits = [ Walk.Seat_granted ]);
    check int "seat returned" 0 (active pool);
    check int "wait removed" 0 (queued pool);
    match !result with
    | Some (Walk.Exhausted { passed = [ Held h ]; standing = Every_slot_resting }) ->
      check visits "did not dispatch" [] !visited;
      check bool "the provider's reset" true (h.slot == slot && Float.equal h.until until);
      false
    | Some (Walk.Answered { passed = []; _ }) ->
      check visits "the grant reached the visit" [ name, true ] !visited;
      true
    | _ -> fail "unexpected result after the queue"
  in
  check bool "still held at grant" false (run "before" (until -. 1.) true);
  check bool "callable at the reset" true (run "at-reset" until true);
  check bool "an undated refusal does not prevent the call" true (run "undated" start false)
;;

(* The resting slot's seat is free and the slots nothing rests are full.
   The walk waits on the full ones instead of calling the resting one. Only
   the CLI wait is awaited, so a walk that called the resting slot first
   still ends, and the checks say what it did. *)
let test_a_free_resting_slot_waits_behind_full_slots_nothing_rests () =
  Eio_main.run
  @@ fun _env ->
  let backpressure =
    Runtime_candidate_backpressure.create_candidate
      ~binding:Runtime_candidate_backpressure.Official_client_binding
  in
  Runtime_candidate_backpressure.note_rate_limit ~candidate:backpressure ~retry_after:(Some 600.);
  let seen = ref [] in
  let on_wait wait = seen := Walk.map_wait (fun slot -> slot.id) wait :: !seen in
  let resting_seats = scheduler () in
  let http = taken_elsewhere () in
  let cli = taken_elsewhere () in
  let visited = ref [] in
  let result = ref None in
  Eio.Fiber.both
    (fun () ->
       result
       := Some
            (walk ~on_wait visited
               [ make ~backpressure "h0" Walk.Http (seats_of (scheduler ())) Answers
               ; make
                   ~quota_scope:(spent_account "waits-behind-full")
                   "r1"
                   Walk.Http
                   (seats_of resting_seats)
                   (Fails { rests = true })
               ; make "h1" Walk.Http (seats_of http) Answers
               ; make "c1" Walk.Cli (seats_of cli) Answers
               ]))
    (fun () ->
       await_queued cli;
       Slot_scheduler.release cli);
  match !result with
  | None -> fail "the walk did not end"
  | Some result ->
    let called, passed = answered result in
    (match !seen with
     | [{ Walk.queues; held_count; postponed_count }] ->
       check (list (list string)) "only the offered candidates shared the wait"
         [["h1"]; ["c1"]] (List.map fst queues);
       check (pair int int) "one stated deadline, one candidate set back"
         (1, 1) (held_count, postponed_count)
     | _ -> fail "expected one observation for the whole wait");
    check string "the slot whose seat freed first answered" "c1" called;
    check (list string) "the deadline and the full slot are distinct"
      [ "held h0"; "full h1" ] passed;
    check visits "the resting slot was not visited" [ "c1", true ] !visited;
    check int "the resting slot's seat was not taken" 0 (active resting_seats);
    check int "the other wait was withdrawn" 0 (queued http)
;;

let test_a_resting_slot_is_called_after_every_slot_nothing_rests_failed () =
  let visited = ref [] in
  let called, passed =
    answered
      (walk visited
         [ make
             ~quota_scope:(spent_account "after-every-failure")
             "r1"
             Walk.Http
             (seats_of (scheduler ()))
             Answers
         ; make "h1" Walk.Http (seats_of (scheduler ())) (Fails { rests = false })
         ; make "c1" Walk.Cli (seats_of (scheduler ())) (Fails { rests = false })
         ])
  in
  check string "the resting slot answered" "r1" called;
  check (list string) "after both slots nothing rests failed" [ "failed h1"; "failed c1" ] passed;
  check visits "the resting HTTP slot came after the CLI slot" [ "h1", true; "c1", true; "r1", true ]
    !visited
;;

let test_a_lane_of_resting_slots_calls_one_at_once () =
  let visited = ref [] in
  let called, passed =
    answered
      (walk visited
         [ make
             ~quota_scope:(spent_account "only-resting")
             "r1"
             Walk.Http
             (seats_of (scheduler ()))
             Answers
         ])
  in
  check string "the resting slot answered" "r1" called;
  check (list string) "nothing was passed" [] passed;
  check visits "it was visited with a seat" [ "r1", true ] !visited
;;

(* The rate limit is noted inside Eio, as the walks note it. *)
let test_a_held_slot_is_not_called_when_only_resting_slots_remain () =
  Eio_main.run
  @@ fun _env ->
  let backpressure =
    Runtime_candidate_backpressure.create_candidate
      ~binding:Runtime_candidate_backpressure.Official_client_binding
  in
  Runtime_candidate_backpressure.note_rate_limit ~candidate:backpressure ~retry_after:(Some 600.);
  let held_seats = scheduler () in
  let visited = ref [] in
  let called, passed =
    answered
      (walk visited
         [ make ~backpressure "h1" Walk.Http (seats_of held_seats) Answers
         ; make
             ~quota_scope:(spent_account "held-beside-resting")
             "r1"
             Walk.Http
             (seats_of (scheduler ()))
             Answers
         ])
  in
  check string "the resting slot answered" "r1" called;
  check (list string) "the held slot was passed" [ "held h1" ] passed;
  check visits "the held slot was not visited" [ "r1", true ] !visited;
  check int "its seat was not taken" 0 (active held_seats)
;;

let standing_after slots =
  match walk (ref []) slots with
  | Walk.Exhausted { passed = _; standing } -> standing
  | Walk.Answered _ | Walk.Stopped _ -> fail "the walk was meant to be exhausted"
;;

let is_resting = function
  | Walk.Every_slot_resting -> true
  | Walk.Not_every_slot_resting -> false
;;

let test_a_lane_rests_only_when_every_slot_refused_for_its_standing () =
  check bool "every slot refused for its account's standing" true
    (is_resting
       (standing_after
          [ make "h1" Walk.Http (seats_of (scheduler ())) (Fails { rests = true })
          ; make "c1" Walk.Cli (seats_of (scheduler ())) (Fails { rests = true })
          ]));
  check bool "one slot failed for another reason" false
    (is_resting
       (standing_after
          [ make "h1" Walk.Http (seats_of (scheduler ())) (Fails { rests = true })
          ; make "c1" Walk.Cli (seats_of (scheduler ())) (Fails { rests = false })
          ]));
  check bool "a lane with no slot does not rest" false (is_resting (standing_after []))
;;

(* An exhausted walk called the busy slot too, so that slot counts for the lane
   by its own failure. *)
let test_a_busy_slot_counts_for_the_lane_by_its_own_failure () =
  Eio_main.run
  @@ fun _env ->
  let rests_when_it fails =
    let busy = taken_elsewhere () in
    match
      walk_while_busy busy (ref [])
        [ make "h1" Walk.Http (seats_of busy) fails
        ; make "c1" Walk.Cli (seats_of (scheduler ())) (Fails { rests = true })
        ]
    with
    | Walk.Exhausted { passed; standing } ->
      check (list string) "both slots failed, the busy one last" [ "failed c1"; "failed h1" ]
        (ruled_out_names passed);
      is_resting standing
    | Walk.Answered _ | Walk.Stopped _ -> fail "the walk was meant to be exhausted"
  in
  check bool "it refused for its account's standing" true (rests_when_it (Fails { rests = true }));
  check bool "it failed for another reason" false (rests_when_it (Fails { rests = false }))
;;

(* An exhausted singleton is evidence for each position it visited,
   including both occurrences of one ID. Its veto on another ID tells
   us nothing about other requests that can still call that slot. *)
let test_curator_singleton_and_account_deadline () =
  Eio_main.run
  @@ fun _ ->
  let module Quota = Runtime_quota_window in
  let module Narrowing = Workspace_memory_narrowing in
  let dated = Quota.scope_of_key_file "/exact-lane-walk-test/dated" in
  let soft = spent_account "curator-veto" in
  let start = Unix.gettimeofday () in
  let until = start +. 600. in
  let hold scope =
    Quota.note_exhausted ~scope ~source:Quota.Provider_quota_refused ~resets_at:until
  in
  hold dated;
  let http = make ~quota_scope:dated "pair" Walk.Http Walk.Refused_before_seat Answers in
  let cli = make "pair" Walk.Cli Walk.Refused_before_seat (Fails { rests = true }) in
  let other = make ~quota_scope:soft "vetoed" Walk.Http Walk.Refused_before_seat Answers in
  let lane = [ http; cli; other ] in
  let eligible s = String.equal s.id "pair" in
  let held now slot =
    Option.is_some
      (Runtime_candidate_standing.stated_until ~now
         ~quota_scope_of:(fun s -> s.quota_scope)
         ~candidate_backpressure_of:(fun s -> s.backpressure)
         slot)
  in
  let visited = ref [] in
  (match walk ~now:(fun () -> start) visited (List.filter eligible lane) with
   | Walk.Exhausted { passed = [ Held a; Failed b ]; standing = Every_slot_resting } ->
     check bool "one hold and a different failed occurrence" true
       (a.slot == http && b.slot == cli)
   | _ -> fail "the walk lost an occurrence or called the held slot");
  let after now = Narrowing.lane_at_rest ~exhausted:eligible ~held:(held now) lane in
  check bool "a soft account is callable by the sibling" false (after start);
  let called, _ = answered (walk ~now:(fun () -> start) visited lane) in
  check string "the sibling gets its answer" "vetoed" called;
  hold soft;
  check bool "a separate deadline covers the vetoed slot" true (after start);
  check bool "at expiry the sibling can run again" false (after until);
  let called, _ = answered (walk ~now:(fun () -> until) visited lane) in
  check string "the first occurrence returns at its deadline" "pair" called
;;

(* RFC exact-lane-walks-one-slot-list section 8: the walk reads one list and
   kind plays no part in its order, so a CLI slot written ahead of an HTTP
   slot is called first and [http, cli, http] is walked as written. *)
let test_the_walk_follows_the_declared_order_whatever_the_kind () =
  let walked_in_order label declared =
    let slots =
      List.map
        (fun (id, kind) -> make id kind (seats_of (scheduler ())) (Fails { rests = false }))
        declared
    in
    check (list bool) (label ^ ": the declared kinds")
      (List.map (fun (_, kind) -> kind = Walk.Cli) declared)
      (List.map (fun slot -> slot.kind = Walk.Cli) slots);
    let visited = ref [] in
    (match walk visited slots with
     | Walk.Exhausted { passed; standing = _ } ->
       check (list string) (label ^ ": passed in declared order")
         (List.map (fun (id, _) -> "failed " ^ id) declared)
         (ruled_out_names passed)
     | Walk.Answered _ | Walk.Stopped _ -> fail "the walk was meant to be exhausted");
    check visits (label ^ ": visited in declared order")
      (List.map (fun (id, _) -> id, true) declared)
      !visited
  in
  walked_in_order "[cli, http]" [ "c1", Walk.Cli; "h1", Walk.Http ];
  walked_in_order "[http, cli, http]" [ "h1", Walk.Http; "c1", Walk.Cli; "h2", Walk.Http ]
;;

(* One split over the one list: the slots nothing rests keep their declared
   order whatever their kind, and a resting slot goes behind them. *)
let test_a_resting_slot_goes_behind_the_ready_ones_of_either_kind () =
  let visited = ref [] in
  let called, passed =
    answered
      (walk visited
         [ make ~quota_scope:(spent_account "resting-cli") "c1" Walk.Cli
             (seats_of (scheduler ())) Answers
         ; make "h1" Walk.Http (seats_of (scheduler ())) (Fails { rests = false })
         ; make "c2" Walk.Cli (seats_of (scheduler ())) (Fails { rests = false })
         ])
  in
  check string "the resting slot answers last" "c1" called;
  check (list string) "the ready slots fail first, in declared order"
    [ "failed h1"; "failed c2" ] passed;
  check visits "visited ready slots first" [ "h1", true; "c2", true; "c1", true ] !visited
;;

(* A failure can change the placement of surviving visits. Reusing the
   previous ready/resting concatenation would lose declaration order here. *)
let test_advance_keeps_surviving_positions () =
  Eio_main.run @@ fun _ ->
  let pressure = Runtime_candidate_backpressure.create_candidate
      ~binding:Runtime_candidate_backpressure.Official_client_binding in
  Runtime_candidate_backpressure.note_rate_limit ~candidate:pressure ~retry_after:(Some 600.);
  let free = scheduler () and busy = taken_elsewhere () in
  let seats = seats_of free in
  let repeat = make "again" Walk.Cli seats (Fails { rests = false }) in
  let held = make ~backpressure:pressure "held" Walk.Http seats Answers in
  let visited = ref [] and heard = ref [] and moves = ref [] in
  let deferred = ref (Some (spent_account "changing-standing")) in
  let called, passed =
    answered (Walk.walk
      ~now:Unix.gettimeofday
      ~quota_scope_of:(fun slot -> if slot.id = "early" then !deferred else None)
      ~candidate_backpressure_of:(fun slot -> slot.backpressure)
      ~seats:(fun slot -> slot.seats)
      ~visit:(visit visited)
      ~on_failed:(fun ~failed:_ -> Ok ())
      ~on_advance:(fun ~failed:(id, _) ~next -> moves := (id, next.id) :: !moves; Ok ())
      ~on_pass:(fun event ->
        heard := event :: !heard;
        match event with
        | Walk.Ruled_out (Failed _) -> deferred := None
        | Walk.Ruled_out (Held _) | Walk.Seats_full _ -> ())
      ~rests:snd
      [ make "early" Walk.Cli seats (Fails { rests = false })
      ; make "busy" Walk.Http (seats_of busy) Answers
      ; held
      ; make "first" Walk.Http seats (Fails { rests = false })
      ; repeat; held; repeat
      ; make "last" Walk.Http seats Answers
      ])
  in
  Slot_scheduler.release busy;
  check string "final answer" "last" called;
  check (list string) "each held, full or failed position has one receipt"
    [ "held held"; "held held"; "failed first"; "failed early";
      "failed again"; "failed again"; "full busy" ] passed;
  check (list string) "observations are ordered" passed (passed_names (List.rev !heard));
  check visits "the previous rest can answer at its own position"
    [ "first", true; "early", true; "again", true; "again", true; "last", true ] !visited;
  check (list (pair string string)) "each next visit follows its actual predecessor"
    [ "first", "early"; "early", "again"; "again", "again"; "again", "last" ]
    (List.rev !moves);
  check int "released the visited seat" 0 (active free)
;;

let test_a_pass_callback_runs_without_a_seat () =
  let free = scheduler () and busy = taken_elsewhere () in
  let visited = ref [] in
  let on_pass = function
    | Walk.Seats_full _ ->
      check int "the visit returned its seat first" 0 (active free);
      raise Exit
    | Walk.Ruled_out _ -> fail "unexpected pass"
  in
  (match walk ~on_pass visited
     [ make "busy" Walk.Http (seats_of busy) Answers
     ; make "free" Walk.Cli (seats_of free) Answers ] with
   | exception Exit -> ()
   | _ -> fail "a failed receipt must reach the caller");
  check visits "the visit had ended" [ "free", true ] !visited;
  check int "the other owner's permit remains" 1 (active busy);
  Slot_scheduler.release busy
;;

let test_only_needed_sources_are_resolved () =
  let free = scheduler () and busy = taken_elsewhere () in
  let run first =
    let classified = ref [] and resolved = ref [] in
    let walked =
      Walk.walk
        ~now:Unix.gettimeofday
        ~quota_scope_of:(fun slot -> classified := slot :: !classified; None)
        ~candidate_backpressure_of:(fun _ -> None)
        ~seats:(fun slot ->
          resolved := slot :: !resolved;
          match slot with
          | `First -> seats_of first
          | `Refuse -> Walk.Refused_before_seat
          | `Unused -> fail "resolved a source after choosing the visit")
        ~visit:(fun slot seat ->
          match slot with
          | `First -> check bool "first holds a permit" true (Option.is_some seat); Walk.Answer ()
          | `Refuse -> check bool "refusal needs no permit" true (Option.is_none seat); Walk.Stop ()
          | `Unused -> fail "visited an unused fallback")
        ~on_failed:(fun ~failed:() -> fail "no failure")
        ~on_advance:(fun ~failed:() ~next:_ -> fail "no advance")
        ~on_pass:(fun _ -> fail "busy before a refusal stays eligible")
        ~rests:(fun () -> false) [ `First; `Refuse; `Unused ]
    in
    check bool "the placement observation remains complete" true
      (List.rev !classified = [ `First; `Refuse; `Unused ]);
    walked, List.rev !resolved
  in
  (match run free with
   | Walk.Answered { slot = `First; value = (); passed = [] }, [ `First ] -> ()
   | _ -> fail "the first free slot ends resolution");
  (match run busy with
   | Walk.Stopped { slot = `Refuse; stop = (); passed = [] }, [ `First; `Refuse ] -> ()
   | _ -> fail "the first pre-seat refusal ends resolution");
  check int "no waiter on the earlier busy slot" 0 (queued busy);
  Slot_scheduler.release busy
;;

let test_cancellation_returns_the_selected_seat () =
  Eio_main.run @@ fun _ ->
  let race point =
    let earlier = taken_elsewhere () and chosen = scheduler () in
    let heard = ref [] in
    let reached, signal = Eio.Promise.create () in
    let block () = Eio.Promise.resolve signal (); Eio.Fiber.await_cancel () in
    let slots = match point with
      | `Advance -> [ `Refused; `Chosen ]
      | `Visit -> [ `Busy; `Chosen ]
    in
    Eio.Fiber.first
      (fun () ->
         let _ = Walk.walk
           ~now:Unix.gettimeofday ~quota_scope_of:(fun _ -> None)
           ~candidate_backpressure_of:(fun _ -> None)
           ~seats:(function
             | `Refused -> Walk.Refused_before_seat
             | `Busy -> seats_of earlier
             | `Chosen -> seats_of chosen)
           ~on_pass:(fun passed -> heard := !heard @ [ passed ])
           ~on_failed:(fun ~failed:() -> Ok ())
           ~on_advance:(fun ~failed:() ~next:_ -> block ())
           ~visit:(fun slot _ ->
             match slot with
             | `Refused -> Walk.Advance ()
             | `Chosen when point = `Visit -> block ()
             | `Busy | `Chosen -> fail "visited past the cancellation point")
           ~rests:(fun () -> false) slots
         in
         fail "the cancelled walk returned a result")
      (fun () ->
         Eio.Promise.await reached;
         check int "the callback runs under its permit" 1 (active chosen));
    check bool "a cut visit tells of the busy slot ahead of it" true
      (!heard
       = (match point with
          | `Advance -> [ Walk.Ruled_out (Failed { slot = `Refused; failure = () }) ]
          | `Visit -> [ Walk.Seats_full `Busy ]));
    check int "the selected permit was returned" 0 (active chosen);
    check int "no waiter after cancellation" 0 (queued chosen);
    check int "the other owner's permit remains" 1 (active earlier);
    Slot_scheduler.release earlier
  in
  List.iter race [ `Advance; `Visit ]
;;

(* [await_stop] puts a race between the grant of a seat and the visit. The
   walk is cut at each turn of the scheduler after the grant, so one of the
   cuts lands between the two. *)
let test_a_walk_cut_around_its_grant_returns_the_seat () =
  Eio_main.run @@ fun _ ->
  let cut_after turns =
    let busy = taken_elsewhere () in
    Eio.Fiber.first
      (fun () ->
         match
           walk ~await_stop:Eio.Fiber.await_cancel (ref [])
             [ make "busy" Walk.Http (seats_of busy) Answers ]
         with
         | Walk.Answered _ -> ()
         | Walk.Exhausted _ | Walk.Stopped _ -> fail "the only slot answers")
      (fun () ->
         await_queued busy;
         Slot_scheduler.release busy;
         for _ = 1 to turns do
           Eio.Fiber.yield ()
         done);
    check int "the granted seat was returned" 0 (active busy);
    check int "no waiter is left" 0 (queued busy)
  in
  List.iter cut_after [ 0; 1; 2; 3; 4; 5 ]
;;

let test_wait_observer_failure_releases_the_seat () =
  Eio_main.run @@ fun _ ->
  let exception Interrupted in
  let busy = taken_elsewhere () and visited = ref [] in
  Eio.Fiber.both
    (fun () ->
       check_raises "a failed observer interrupts the visit" Interrupted (fun () ->
         ignore (walk ~on_wait_end:(fun _ ~elapsed_ms:_ -> raise Interrupted) visited
                   [ make "busy" Walk.Http (seats_of busy) Answers ])))
    (fun () -> await_queued busy; Slot_scheduler.release busy);
  check visits "no dispatch" [] !visited;
  check int "no retained permit" 0 (active busy);
  check int "no retained waiter" 0 (queued busy)
;;

let () =
  run
    "exact_lane_walk"
    [ ( "seats"
      , [ test_case "resolve seat sources only up to the chosen visit" `Quick
            test_only_needed_sources_are_resolved
        ; test_case
            "a full slot is passed for a free slot of the other kind"
            `Quick
            test_a_full_slot_is_passed_for_a_free_slot_of_the_other_kind
        ; test_case
            "a refused slot is visited when the walk reaches it"
            `Quick
            test_a_refused_slot_is_visited_when_the_walk_reaches_it
        ; test_case
            "a refused slot does not pass a busy slot as full"
            `Quick
            test_a_refused_slot_does_not_pass_a_busy_slot_as_full
        ; test_case
            "a busy slot is waited for after the free ones failed"
            `Quick
            test_a_busy_slot_is_waited_for_after_the_free_ones_failed
        ; test_case "a failure is heard before the walk waits" `Quick
            test_a_failure_is_heard_before_the_walk_waits
        ; test_case
            "when every slot is full the first seat to free is called"
            `Quick
            test_when_every_slot_is_full_the_first_seat_to_free_is_called
        ; test_case "a lane ends the wait for a seat" `Quick
            test_a_lane_ends_the_wait_for_a_seat
        ; test_case "a free seat is used whatever the lane awaits" `Quick
            test_a_free_seat_is_used_whatever_the_lane_awaits
        ] )
    ; ( "steps"
      , [ test_case
            "a failed slot moves on and the move is recorded"
            `Quick
            test_a_failed_slot_moves_on_and_the_move_is_recorded
        ; test_case "advance retains surviving positions and rechecks rest" `Quick
            test_advance_keeps_surviving_positions
        ; test_case "cancellation releases the seat during advance and visit" `Quick
            test_cancellation_returns_the_selected_seat
        ; test_case "a walk cut around its grant gives the seat back" `Quick
            test_a_walk_cut_around_its_grant_returns_the_seat
        ; test_case "a failing wait observer gives the seat back" `Quick
            test_wait_observer_failure_releases_the_seat
        ; test_case "a pass callback runs without a seat" `Quick
            test_a_pass_callback_runs_without_a_seat
        ; test_case
            "a refused move stops before the next slot and returns its seat"
            `Quick
            test_a_refused_move_stops_before_the_next_slot_and_returns_its_seat
        ; test_case "the failure that leaves no slot is not heard" `Quick
            test_the_failure_that_leaves_no_slot_is_not_heard
        ; test_case "a refused failure stops at the failed slot" `Quick
            test_a_refused_failure_stops_at_the_failed_slot
        ; test_case "a stopping visit ends the walk" `Quick test_a_stopping_visit_ends_the_walk
        ; test_case
            "each pass is heard when it happens"
            `Quick
            test_each_pass_is_heard_when_it_happens
        ] )
    ; ( "order"
      , [ test_case
            "a slot its provider holds is passed and not called"
            `Quick
            test_a_slot_its_provider_holds_is_passed_and_not_called
        ; test_case "a Retry-After in the queue leaves earlier positions callable" `Quick
            test_a_provider_hold_can_arrive_in_the_queue
        ; test_case "a queued account is held only until its stated reset" `Quick
            test_grant_uses_the_provider_time_at_release
        ; test_case
            "the walk follows the declared order whatever the kind"
            `Quick
            test_the_walk_follows_the_declared_order_whatever_the_kind
        ; test_case
            "a resting slot goes behind the ready ones of either kind"
            `Quick
            test_a_resting_slot_goes_behind_the_ready_ones_of_either_kind
        ; test_case
            "a lane rests only when every slot refused for its standing"
            `Quick
            test_a_lane_rests_only_when_every_slot_refused_for_its_standing
        ; test_case "a curator veto needs a separate account deadline" `Quick
            test_curator_singleton_and_account_deadline
        ; test_case
            "a busy slot counts for the lane by its own failure"
            `Quick
            test_a_busy_slot_counts_for_the_lane_by_its_own_failure
        ] )
    ; ( "resting"
      , [ test_case
            "a free resting slot waits behind full slots nothing rests"
            `Quick
            test_a_free_resting_slot_waits_behind_full_slots_nothing_rests
        ; test_case
            "a resting slot is called after every slot nothing rests failed"
            `Quick
            test_a_resting_slot_is_called_after_every_slot_nothing_rests_failed
        ; test_case
            "a lane of resting slots calls one at once"
            `Quick
            test_a_lane_of_resting_slots_calls_one_at_once
        ; test_case
            "a held slot is not called when only resting slots remain"
            `Quick
            test_a_held_slot_is_not_called_when_only_resting_slots_remain
        ] )
    ]
;;

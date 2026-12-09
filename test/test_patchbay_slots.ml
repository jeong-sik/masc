(* A cable remembers what it delivered per subject and per sender: the
   Keeper whose act made the envelope (cable RFC §6.2-1, user decision
   2026-12-09). Without progress a cable delivers once for each sender and
   then stops, so two Keepers that wake each other stop after each has sent
   once, and one sender's wake never holds back another sender. *)

let parse_patch ~id toml =
  match Patchbay_toml.parse_toml ~id toml with
  | Ok doc -> doc
  | Error e ->
      Alcotest.failf "patch %s did not parse: %s" id
        (Patchbay_toml.parse_error_to_string e)

let slug raw =
  match Patchbay_first_class.validate_slug raw with
  | Ok s -> s
  | Error msg -> Alcotest.failf "bad slug %s: %s" raw msg

let woke effects =
  List.filter_map
    (function
      | Patchbay_engine.Wake_keeper { keeper_name; _ } -> Some keeper_name
      | Patchbay_engine.Enqueued_group_inbox _
      | Patchbay_engine.Emit_derived_trigger _
      | Patchbay_engine.Quorum_understaffed _
      | Patchbay_engine.Trigger_addon_refresh _
      | Patchbay_engine.Trigger_addon_act _
      | Patchbay_engine.Trigger_fusion_deliberate _ ->
          None)
    effects

let stalls effects =
  List.filter_map
    (function
      | Patchbay_engine.Emit_derived_trigger
          { fact = Patchbay_signal.Patch_stalled; source; _ } ->
          Some (Patchbay_first_class.module_addr_to_string source)
      | Patchbay_engine.Emit_derived_trigger _
      | Patchbay_engine.Wake_keeper _
      | Patchbay_engine.Enqueued_group_inbox _
      | Patchbay_engine.Quorum_understaffed _
      | Patchbay_engine.Trigger_addon_refresh _
      | Patchbay_engine.Trigger_addon_act _
      | Patchbay_engine.Trigger_fusion_deliberate _ ->
          None)
    effects

let stepper ?(rosters = []) patch =
  fun st env ->
    Patchbay_engine.step_trigger ~patches:[ patch ] ~eval_gate:(fun _ -> true)
      ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      st env

let tool_succeeded ~n ~keeper =
  Patchbay_producer.envelope
    (Patchbay_producer.Tool_settled
       {
         event_id = Printf.sprintf "tool-%d" n;
         tool_name = "masc_tasks";
         outcome = Patchbay_producer.Succeeded;
         actor = Some keeper;
       })

let turn_closed ~n ~keeper =
  Patchbay_producer.envelope
    (Patchbay_producer.Keeper_turn_closed
       { event_id = Printf.sprintf "closed-%d" n; keeper_name = keeper })

let counted st ~keeper ~task ~content =
  match
    Patchbay_engine.record_progress st ~keeper_name:keeper
      ~kind:Patchbay_progress.Task ~ref_id:task ~content_digest:content
  with
  | Ok (st', Patchbay_wake_laws.Count_progress) -> st'
  | Ok (_, Patchbay_wake_laws.Skip_progress) ->
      Alcotest.failf "expected %s %s %s to count" keeper task content
  | Error msg -> Alcotest.failf "record_progress failed: %s" msg

let started st keeper = Patchbay_engine.release_keeper_wakes st ~keeper_name:keeper
let names = Alcotest.(list string)
let idle = Patchbay_engine.Member_idle
let busy = Patchbay_engine.Member_busy

let pair_rosters ~a ~b : Patchbay_engine.group_roster list =
  [ { group_id = slug "pair"; members = [ ("a", a); ("b", b) ] } ]

let call_wakes_the_other ~port =
  parse_patch ~id:"ping-pong"
    (Printf.sprintf
       {|
[patch]
name = "Ping-pong"

[[cables]]
id = "call-wakes-the-other"
from = "tool:masc_tasks.out.succeeded"
to = "group:pair.in.%s"
wake = "now"
exclude_actor = true
|}
       port)

(* Whoever the cable wakes starts a turn and calls the tool again, until a
   call wakes nobody. Returns the rounds and the state after the last call. *)
let ping_pong ~first st0 ~from_call =
  let step =
    stepper ~rosters:(pair_rosters ~a:idle ~b:idle)
      (call_wakes_the_other ~port:"dispatch_one")
  in
  let rec go st n caller rounds =
    if n > from_call + 6 then
      (List.rev ("still running" :: rounds), st)
    else
      let st', fx = step st (tool_succeeded ~n ~keeper:caller) in
      match woke fx with
      | [ next ] ->
          go (started st' next) (n + 1) next
            (Printf.sprintf "%s wakes %s" caller next :: rounds)
      | [] ->
          ( List.rev
              (Printf.sprintf "%s stalls at %s" caller
                 (String.concat "," (stalls fx))
              :: rounds),
            st' )
      | many ->
          ( List.rev
              (Printf.sprintf "%s wakes %s" caller (String.concat "+" many)
              :: rounds),
            st' )
  in
  go st0 from_call first []

let test_a_ping_pong_stops_after_each_side_sends_once () =
  let rounds, _ = ping_pong ~first:"a" Patchbay_engine.empty_state ~from_call:1 in
  Alcotest.check names "without earlier progress"
    [ "a wakes b"; "b wakes a"; "a stalls at group:pair" ]
    rounds;
  let with_history =
    counted
      (counted Patchbay_engine.empty_state ~keeper:"a" ~task:"task-a"
         ~content:"a-old")
      ~keeper:"b" ~task:"task-b" ~content:"b-old"
  in
  let rounds, stopped = ping_pong ~first:"a" with_history ~from_call:1 in
  Alcotest.check names "each side with its own earlier progress"
    [ "a wakes b"; "b wakes a"; "a stalls at group:pair" ]
    rounds;
  (* Progress on b's side alone changes what both senders compare: b is
     part of the group either way. *)
  let moved = counted stopped ~keeper:"b" ~task:"task-b" ~content:"b-new" in
  let rounds, _ = ping_pong ~first:"a" moved ~from_call:10 in
  Alcotest.check names "b's progress lets both directions deliver once more"
    [ "a wakes b"; "b wakes a"; "a stalls at group:pair" ]
    rounds

let test_a_queued_call_does_not_hold_back_the_other_sender () =
  let pair = slug "pair" in
  let patch = call_wakes_the_other ~port:"dispatch_one" in
  let both_busy = stepper ~rosters:(pair_rosters ~a:busy ~b:busy) patch in
  let st1, fx1 = both_busy Patchbay_engine.empty_state (tool_succeeded ~n:1 ~keeper:"a") in
  Alcotest.check names "a's call waits in the inbox" [] (woke fx1);
  let st2, drained =
    Patchbay_engine.drain_group_on_member_idle ~group_id:pair ~keeper_name:"a"
      st1
  in
  Alcotest.check names "a cannot take its own call" []
    (woke (Option.to_list drained));
  let st3 = counted st2 ~keeper:"b" ~task:"task-b" ~content:"b-work" in
  let a_idle = stepper ~rosters:(pair_rosters ~a:idle ~b:busy) patch in
  let _, fx4 = a_idle st3 (tool_succeeded ~n:2 ~keeper:"b") in
  Alcotest.check names "b's call wakes the idle a" [ "a" ] (woke fx4)

let test_a_broadcast_wake_does_not_hold_back_the_woken_sender () =
  let patch = call_wakes_the_other ~port:"broadcast" in
  let step = stepper ~rosters:(pair_rosters ~a:idle ~b:busy) patch in
  let st1, fx1 = step Patchbay_engine.empty_state (tool_succeeded ~n:1 ~keeper:"a") in
  Alcotest.check names "a's call wakes b" [ "b" ] (woke fx1);
  (* b's current turn began before that wake, so the wake is still
     pending while b calls the tool. *)
  let st2 = counted st1 ~keeper:"b" ~task:"task-b" ~content:"b-work" in
  let _, fx3 = step st2 (tool_succeeded ~n:2 ~keeper:"b") in
  Alcotest.check names "b's call wakes a" [ "a" ] (woke fx3)

let two_cable_loop =
  parse_patch ~id:"two-cable-loop"
    {|
[patch]
name = "Two-cable loop"

[[cables]]
id = "a-wakes-b"
from = "keeper:a.out.turn_closed"
to = "keeper:b.in.inbox"
wake = "now"

[[cables]]
id = "b-wakes-a"
from = "keeper:b.out.turn_closed"
to = "keeper:a.in.inbox"
wake = "now"
|}

(* a closes a turn, which wakes b; b closes one, which wakes a; and so on
   until a close wakes nobody. *)
let close_in_turn st0 ~from_close =
  let step = stepper two_cable_loop in
  let rec go st n closer rounds =
    if n > from_close + 6 then
      (List.rev ("still running" :: rounds), st)
    else
      let st', fx = step st (turn_closed ~n ~keeper:closer) in
      match woke fx with
      | [ next ] ->
          go (started st' next) (n + 1) next
            (Printf.sprintf "%s wakes %s" closer next :: rounds)
      | [] ->
          ( List.rev
              (Printf.sprintf "%s stalls at %s" closer
                 (String.concat "," (stalls fx))
              :: rounds),
            st' )
      | many ->
          ( List.rev
              (Printf.sprintf "%s wakes %s" closer (String.concat "+" many)
              :: rounds),
            st' )
  in
  go st0 from_close "a" []

let test_a_loop_over_two_cables_stops_and_progress_restarts_it () =
  let rounds, stopped = close_in_turn Patchbay_engine.empty_state ~from_close:1 in
  Alcotest.check names "without progress"
    [ "a wakes b"; "b wakes a"; "a stalls at keeper:b" ]
    rounds;
  let moved = counted stopped ~keeper:"a" ~task:"task-a" ~content:"a-work" in
  let rounds, _ = close_in_turn moved ~from_close:10 in
  Alcotest.check names "a's progress alone opens both cables once"
    [ "a wakes b"; "b wakes a"; "a stalls at keeper:b" ]
    rounds

let () =
  Alcotest.run "patchbay_slots"
    [
      ( "per sender",
        [
          Alcotest.test_case "a ping-pong stops after each side sends once"
            `Quick test_a_ping_pong_stops_after_each_side_sends_once;
          Alcotest.test_case "a queued call does not hold back the other sender"
            `Quick test_a_queued_call_does_not_hold_back_the_other_sender;
          Alcotest.test_case
            "a broadcast wake does not hold back the woken sender" `Quick
            test_a_broadcast_wake_does_not_hold_back_the_woken_sender;
          Alcotest.test_case
            "a loop over two cables stops, progress restarts it" `Quick
            test_a_loop_over_two_cables_stops_and_progress_restarts_it;
        ] );
    ]

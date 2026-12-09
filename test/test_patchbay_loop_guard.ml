(* A saved patch whose Keepers wake each other without leaving anything new
   stops after one round, says so once on out.stalled, and runs again when
   progress appears (RFC-a-patch-cable-connects-named-jacks-across-modules
   §6.2, RFC-patchbay-stages-first-class-modules-across-bays §7.5). *)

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

let progress st ~keeper ~task ~content =
  match
    Patchbay_engine.record_progress st ~keeper_name:keeper
      ~kind:Patchbay_progress.Task ~ref_id:task ~content_digest:content
  with
  | Ok (st', step) -> (st', step)
  | Error msg -> Alcotest.failf "record_progress failed: %s" msg

let counted st ~keeper ~task ~content =
  match progress st ~keeper ~task ~content with
  | st', Patchbay_wake_laws.Count_progress -> st'
  | _, Patchbay_wake_laws.Skip_progress ->
      Alcotest.failf "expected %s %s %s to count" keeper task content

let started st keeper = Patchbay_engine.release_keeper_wakes st ~keeper_name:keeper
let names = Alcotest.(list string)

let tool_loop_patch =
  parse_patch ~id:"tool-loop"
    {|
[patch]
name = "Tool loop"

[[cables]]
id = "tool-to-k"
from = "tool:masc_tasks.out.succeeded"
to = "keeper:k.in.inbox"
wake = "now"

[[cables]]
id = "k-stalled"
from = "keeper:k.out.stalled"
to = "keeper:ops.in.inbox"
wake = "now"
|}

let test_tool_loop_blocks_at_second_wake () =
  let step = stepper tool_loop_patch in
  let st1, fx1 = step Patchbay_engine.empty_state (tool_succeeded ~n:1 ~keeper:"k") in
  Alcotest.check names "first call wakes k" [ "k" ] (woke fx1);
  Alcotest.check names "no stall yet" [] (stalls fx1);
  let st2, fx2 = step (started st1 "k") (tool_succeeded ~n:2 ~keeper:"k") in
  Alcotest.check names "second call without progress stalls at keeper:k"
    [ "keeper:k" ] (stalls fx2);
  Alcotest.check names "only the stall listener wakes" [ "ops" ] (woke fx2);
  let rec quiet st n =
    if n > 5 then st
    else
      let st', fx = step (started st "k") (tool_succeeded ~n ~keeper:"k") in
      Alcotest.check names (Printf.sprintf "call %d: no stall again" n) [] (stalls fx);
      Alcotest.check names (Printf.sprintf "call %d: nobody wakes" n) [] (woke fx);
      quiet st' (n + 1)
  in
  let st6 = quiet st2 3 in
  let st7 = counted st6 ~keeper:"k" ~task:"task-1" ~content:"rev-a" in
  let _, fx7 = step st7 (tool_succeeded ~n:7 ~keeper:"k") in
  Alcotest.check names "progress wakes k again" [ "k" ] (woke fx7)

let test_progress_before_the_event_keeps_looping () =
  let step = stepper tool_loop_patch in
  let st1, _ = step Patchbay_engine.empty_state (tool_succeeded ~n:1 ~keeper:"k") in
  let st2 = counted (started st1 "k") ~keeper:"k" ~task:"task-1" ~content:"rev-a" in
  let st3, fx3 = step st2 (tool_succeeded ~n:2 ~keeper:"k") in
  Alcotest.check names "new Task content wakes k" [ "k" ] (woke fx3);
  let st4, skipped = progress (started st3 "k") ~keeper:"k" ~task:"task-1" ~content:"rev-a" in
  Alcotest.(check bool) "the same content is not counted twice" true
    (match skipped with
    | Patchbay_wake_laws.Skip_progress -> true
    | Patchbay_wake_laws.Count_progress -> false);
  let st5, fx5 = step st4 (tool_succeeded ~n:3 ~keeper:"k") in
  Alcotest.check names "repeated content stalls" [ "keeper:k" ] (stalls fx5);
  let st6 = counted (started st5 "k") ~keeper:"k" ~task:"task-1" ~content:"rev-b" in
  let _, fx6 = step st6 (tool_succeeded ~n:4 ~keeper:"k") in
  Alcotest.check names "changed content wakes k" [ "k" ] (woke fx6)

let test_two_turn_closed_branches_join_into_the_same_keeper () =
  let patch =
    parse_patch ~id:"join-loop"
      {|
[patch]
name = "Join loop"

[[utilities]]
id = "pair"
kind = "join"
slots = ["a", "b"]

[[cables]]
id = "closed-a"
from = "keeper:c.out.turn_closed"
to = "utility:pair.in.slot:a"

[[cables]]
id = "closed-b"
from = "keeper:c.out.turn_closed"
to = "utility:pair.in.slot:b"

[[cables]]
id = "pair-fire"
from = "utility:pair.out.fire"
to = "keeper:c.in.inbox"
wake = "now"
|}
  in
  let step = stepper patch in
  let st1, fx1 = step Patchbay_engine.empty_state (turn_closed ~n:1 ~keeper:"c") in
  Alcotest.check names "the released pair wakes c" [ "c" ] (woke fx1);
  let st2, fx2 = step (started st1 "c") (turn_closed ~n:2 ~keeper:"c") in
  Alcotest.check names "an empty round stalls at keeper:c" [ "keeper:c" ] (stalls fx2);
  Alcotest.check names "nobody wakes" [] (woke fx2);
  let st3, fx3 = step (started st2 "c") (turn_closed ~n:3 ~keeper:"c") in
  Alcotest.check names "the stall is announced once" [] (stalls fx3);
  Alcotest.check names "still nobody wakes" [] (woke fx3);
  let st4 = counted (started st3 "c") ~keeper:"c" ~task:"task-9" ~content:"rev-1" in
  let _, fx4 = step st4 (turn_closed ~n:4 ~keeper:"c") in
  Alcotest.check names "progress releases the pair into c again" [ "c" ] (woke fx4)

let test_count_to_five_through_a_gate () =
  let patch =
    parse_patch ~id:"count-to-five"
      {|
[patch]
name = "Count to five"

[[utilities]]
id = "still-counting"
kind = "gate"
gate = "approval_clear"

[[cables]]
id = "closed-to-gate"
from = "keeper:c.out.turn_closed"
to = "utility:still-counting.in.trigger"

[[cables]]
id = "gate-to-c"
from = "utility:still-counting.out.fire"
to = "keeper:c.in.inbox"
wake = "now"

[[cables]]
id = "c-stalled"
from = "keeper:c.out.stalled"
to = "keeper:ops.in.inbox"
wake = "now"
|}
  in
  let step = stepper patch in
  let st1, fx1 = step Patchbay_engine.empty_state (turn_closed ~n:0 ~keeper:"c") in
  Alcotest.check names "the first close wakes c" [ "c" ] (woke fx1);
  let rec count st n =
    if n > 5 then st
    else
      let st_measured =
        counted (started st "c") ~keeper:"c" ~task:"count"
          ~content:(Printf.sprintf "measured-%d" n)
      in
      let st', fx = step st_measured (turn_closed ~n ~keeper:"c") in
      Alcotest.check names (Printf.sprintf "round %d wakes c" n) [ "c" ] (woke fx);
      Alcotest.check names (Printf.sprintf "round %d does not stall" n) [] (stalls fx);
      count st' (n + 1)
  in
  let st6 = count st1 1 in
  let st7, fx7 = step (started st6 "c") (turn_closed ~n:6 ~keeper:"c") in
  Alcotest.check names "a round without a measurement stalls once" [ "keeper:c" ]
    (stalls fx7);
  Alcotest.check names "ops hears the stall" [ "ops" ] (woke fx7);
  let _, fx8 = step (started st7 "c") (turn_closed ~n:7 ~keeper:"c") in
  Alcotest.check names "no second notice" [] (stalls fx8);
  Alcotest.check names "no wake either" [] (woke fx8)

let test_a_pending_wake_coalesces () =
  let patch =
    parse_patch ~id:"pending"
      {|
[patch]
name = "Pending"

[[cables]]
id = "tool-to-k"
from = "tool:masc_tasks.out.succeeded"
to = "keeper:k.in.inbox"
wake = "at_tick"

[[cables]]
id = "k-stalled"
from = "keeper:k.out.stalled"
to = "keeper:ops.in.inbox"
wake = "now"
|}
  in
  let step = stepper patch in
  let held st =
    Patchbay_engine.last_sample_hold_digest st ~patch_id:"pending"
      ~cable_id:"tool-to-k" ~subject_key:"masc_tasks"
  in
  let st1, fx1 = step Patchbay_engine.empty_state (tool_succeeded ~n:1 ~keeper:"k") in
  Alcotest.check names "first call wakes k at the tick" [ "k" ] (woke fx1);
  let st2 = counted st1 ~keeper:"k" ~task:"task-1" ~content:"rev-a" in
  let st3, fx3 = step st2 (tool_succeeded ~n:2 ~keeper:"k") in
  Alcotest.check names "a new value waits for the pending wake" [] (woke fx3);
  Alcotest.check names "waiting is not a stall" [] (stalls fx3);
  Alcotest.(check (option string)) "the held value stays" (held st1) (held st3);
  let st4, fx4 = step st3 (tool_succeeded ~n:3 ~keeper:"k") in
  Alcotest.check names "still waiting" [] (woke fx4 @ stalls fx4);
  let _, fx5 = step (started st4 "k") (tool_succeeded ~n:4 ~keeper:"k") in
  Alcotest.check names "after k's turn starts the new value wakes k" [ "k" ] (woke fx5)

let test_carry_blocks_without_announcing () =
  let patch =
    parse_patch ~id:"carry"
      {|
[patch]
name = "Carry"

[[cables]]
id = "tool-to-k"
from = "tool:masc_tasks.out.succeeded"
to = "keeper:k.in.inbox"
wake = "carry"

[[cables]]
id = "k-stalled"
from = "keeper:k.out.stalled"
to = "keeper:ops.in.inbox"
wake = "now"
|}
  in
  let step = stepper patch in
  let st1, fx1 = step Patchbay_engine.empty_state (tool_succeeded ~n:1 ~keeper:"k") in
  Alcotest.check names "the first call leaves a receipt for k" [ "k" ] (woke fx1);
  let st2, fx2 = step st1 (tool_succeeded ~n:2 ~keeper:"k") in
  Alcotest.check names "a blocked carry cable says nothing" [] (stalls fx2);
  Alcotest.check names "and wakes nobody" [] (woke fx2);
  let st3 = counted st2 ~keeper:"k" ~task:"task-1" ~content:"rev-a" in
  let _, fx3 = step st3 (tool_succeeded ~n:3 ~keeper:"k") in
  Alcotest.check names "carry needs no turn in between" [ "k" ] (woke fx3)

let test_one_way_flow_wakes_on_source_progress () =
  let patch =
    parse_patch ~id:"one-way"
      {|
[patch]
name = "One way"

[[cables]]
id = "a-to-b"
from = "keeper:a.out.turn_closed"
to = "keeper:b.in.inbox"
wake = "now"
|}
  in
  let step = stepper patch in
  let st1, fx1 = step Patchbay_engine.empty_state (turn_closed ~n:1 ~keeper:"a") in
  Alcotest.check names "a's close wakes b" [ "b" ] (woke fx1);
  let st2, fx2 = step (started st1 "b") (turn_closed ~n:2 ~keeper:"a") in
  Alcotest.check names "nothing new on either side stalls at keeper:b" [ "keeper:b" ]
    (stalls fx2);
  let st3 = counted (started st2 "b") ~keeper:"a" ~task:"task-1" ~content:"rev-a" in
  let _, fx3 = step st3 (turn_closed ~n:3 ~keeper:"a") in
  Alcotest.check names "a's progress wakes b without b's progress" [ "b" ] (woke fx3)

let test_all_idle_compares_the_group_progress () =
  let builders = slug "builders" in
  let rosters : Patchbay_engine.group_roster list =
    [
      {
        group_id = builders;
        members =
          [ ("m1", Patchbay_engine.Member_idle); ("m2", Patchbay_engine.Member_idle) ];
      };
    ]
  in
  let patch =
    parse_patch ~id:"idle"
      {|
[patch]
name = "Idle"

[[cables]]
id = "idle-to-lead"
from = "group:builders.out.all_idle"
to = "keeper:lead.in.inbox"
wake = "now"
|}
  in
  let step = stepper ~rosters patch in
  let all_idle n =
    Patchbay_producer.envelope
      (Patchbay_producer.Group_all_idle
         { event_id = Printf.sprintf "idle-%d" n; group_id = builders })
  in
  let st1, fx1 = step Patchbay_engine.empty_state (all_idle 1) in
  Alcotest.check names "all_idle wakes lead" [ "lead" ] (woke fx1);
  let st2, fx2 = step (started st1 "lead") (all_idle 2) in
  Alcotest.check names "an idle group with nothing new stalls at keeper:lead"
    [ "keeper:lead" ] (stalls fx2);
  let st3 = counted (started st2 "lead") ~keeper:"m2" ~task:"task-1" ~content:"rev-a" in
  let _, fx3 = step st3 (all_idle 3) in
  Alcotest.check names "a member's progress wakes lead again" [ "lead" ] (woke fx3)

let test_a_queued_wake_waits_on_the_member_who_takes_it () =
  let reviewers = slug "reviewers" in
  let roster status : Patchbay_engine.group_roster list =
    [ { group_id = reviewers; members = [ ("r1", status); ("r2", status) ] } ]
  in
  let patch =
    parse_patch ~id:"queued"
      {|
[patch]
name = "Queued"

[[cables]]
id = "tool-to-reviewers"
from = "tool:masc_tasks.out.succeeded"
to = "group:reviewers.in.dispatch_one"
wake = "now"
|}
  in
  let busy = stepper ~rosters:(roster Patchbay_engine.Member_busy) patch in
  let st1, fx1 = busy Patchbay_engine.empty_state (tool_succeeded ~n:1 ~keeper:"k") in
  Alcotest.check names "everyone busy: nobody woken yet" [] (woke fx1);
  Alcotest.(check int) "one item queued" 1
    (List.length (Patchbay_engine.group_inbox st1 ~group_id:reviewers));
  let st2 = counted st1 ~keeper:"k" ~task:"task-1" ~content:"rev-a" in
  let st3, fx3 = busy (started st2 "r1") (tool_succeeded ~n:2 ~keeper:"k") in
  Alcotest.check names "the queued item still waits" [] (woke fx3);
  Alcotest.(check int) "nothing more is queued" 1
    (List.length (Patchbay_engine.group_inbox st3 ~group_id:reviewers));
  let st4, drained =
    Patchbay_engine.drain_group_on_member_idle ~group_id:reviewers
      ~keeper_name:"r2" st3
  in
  Alcotest.check names "r2 takes the item" [ "r2" ]
    (woke (Option.to_list drained));
  let st5, fx5 = busy (started st4 "r1") (tool_succeeded ~n:3 ~keeper:"k") in
  Alcotest.check names "r1's turn does not release r2's wake" [] (woke fx5);
  let idle = stepper ~rosters:(roster Patchbay_engine.Member_idle) patch in
  let _, fx6 = idle (started st5 "r2") (tool_succeeded ~n:4 ~keeper:"k") in
  Alcotest.(check int) "r2's turn releases the cable" 1 (List.length (woke fx6))

let test_state_v3_round_trip_and_v2_refusal () =
  let step = stepper tool_loop_patch in
  let st1, _ = step Patchbay_engine.empty_state (tool_succeeded ~n:1 ~keeper:"k") in
  let st2 = counted st1 ~keeper:"k" ~task:"task-1" ~content:"rev-a" in
  let wire = Patchbay_engine.state_to_yojson st2 in
  (match Patchbay_engine.state_of_yojson wire with
  | Ok restored ->
      Alcotest.(check string) "v3 JSON round trip" (Yojson.Safe.to_string wire)
        (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson restored));
      let _, fx = step restored (tool_succeeded ~n:2 ~keeper:"k") in
      Alcotest.check names "the restored pending wake still holds" [] (woke fx)
  | Error msg -> Alcotest.failf "v3 state did not read back: %s" msg);
  let v2 : Yojson.Safe.t =
    `Assoc
      [
        ("version", `Int 2);
        ("next_seq", `Int 1);
        ("join_arrivals", `List []);
        ("sample_hold_digests", `List []);
        ("turn_feedback_digests", `List []);
        ("cable_activity", `List []);
        ("group_rr_cursor", `List []);
        ("group_inboxes", `List []);
      ]
  in
  match Patchbay_engine.state_of_yojson v2 with
  | Ok _ -> Alcotest.fail "a v2 state file must be refused"
  | Error msg ->
      Alcotest.(check string) "the error names both versions"
        "unsupported patchbay state version 2 (this build reads 3)" msg

let () =
  Alcotest.run "patchbay_loop_guard"
    [
      ( "loop guard",
        [
          Alcotest.test_case "a tool loop blocks at the second wake" `Quick
            test_tool_loop_blocks_at_second_wake;
          Alcotest.test_case "progress before the event keeps looping" `Quick
            test_progress_before_the_event_keeps_looping;
          Alcotest.test_case "two turn_closed branches join into one Keeper" `Quick
            test_two_turn_closed_branches_join_into_the_same_keeper;
          Alcotest.test_case "count to five through a gate" `Quick
            test_count_to_five_through_a_gate;
          Alcotest.test_case "a pending wake coalesces" `Quick
            test_a_pending_wake_coalesces;
          Alcotest.test_case "carry blocks without announcing" `Quick
            test_carry_blocks_without_announcing;
          Alcotest.test_case "one-way flow wakes on source progress" `Quick
            test_one_way_flow_wakes_on_source_progress;
          Alcotest.test_case "all_idle compares the group progress" `Quick
            test_all_idle_compares_the_group_progress;
          Alcotest.test_case "a queued wake waits on the member who takes it"
            `Quick test_a_queued_wake_waits_on_the_member_who_takes_it;
          Alcotest.test_case "state v3 round trip, v2 refused" `Quick
            test_state_v3_round_trip_and_v2_refusal;
        ] );
    ]

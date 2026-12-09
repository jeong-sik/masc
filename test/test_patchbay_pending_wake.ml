(* When a cable's pending wake turns on and when it clears
   (RFC-patchbay-stages-first-class-modules-across-bays §7.14, "엔진이 지킬
   것"; RFC-a-patch-cable-connects-named-jacks-across-modules §6.2-2). The
   pending wake has the Sample & Hold key (patch, cable, subject, sender), the first
   turn of any Keeper it woke clears it, and so do a lost wake and a boot. *)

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
  |> List.sort String.compare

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

let queued effects =
  List.filter_map
    (function
      | Patchbay_engine.Enqueued_group_inbox item ->
          Some (Patchbay_first_class.slug_to_string item.group_id)
      | Patchbay_engine.Wake_keeper _
      | Patchbay_engine.Emit_derived_trigger _
      | Patchbay_engine.Quorum_understaffed _
      | Patchbay_engine.Trigger_addon_refresh _
      | Patchbay_engine.Trigger_addon_act _
      | Patchbay_engine.Trigger_fusion_deliberate _ ->
          None)
    effects

let stepper ?(rosters = []) ?(owner = fun ~subject_key:_ -> None) patch =
  fun st env ->
    Patchbay_engine.step_trigger ~patches:[ patch ] ~eval_gate:(fun _ -> true)
      ~rosters ~owner_of_subject:owner st env

let idle_roster group members : Patchbay_engine.group_roster =
  {
    group_id = group;
    members = List.map (fun m -> (m, Patchbay_engine.Member_idle)) members;
  }

let busy_roster group members : Patchbay_engine.group_roster =
  {
    group_id = group;
    members = List.map (fun m -> (m, Patchbay_engine.Member_busy)) members;
  }

let tool_succeeded ~n =
  Patchbay_producer.envelope
    (Patchbay_producer.Tool_settled
       {
         event_id = Printf.sprintf "tool-%d" n;
         tool_name = "masc_tasks";
         outcome = Patchbay_producer.Succeeded;
         actor = Some "k";
       })

let turn_closed ~n ~keeper =
  Patchbay_producer.envelope
    (Patchbay_producer.Keeper_turn_closed
       { event_id = Printf.sprintf "closed-%d" n; keeper_name = keeper })

let task_submitted ~n ~task ~rev =
  Patchbay_producer.envelope
    (Patchbay_producer.Task_moved
       {
         event_id = Printf.sprintf "submit-%d" n;
         task_id = task;
         move = Patchbay_producer.Submitted;
         revision_digest = rev;
         actor = Some "author";
       })

let counted st ~keeper ~task ~content =
  match
    Patchbay_engine.record_progress st ~keeper_name:keeper
      ~kind:Patchbay_progress.Task ~ref_id:task ~content_digest:content
  with
  | Ok (st', Patchbay_wake_laws.Count_progress) -> st'
  | Ok (_, Patchbay_wake_laws.Skip_progress) ->
      Alcotest.failf "expected %s %s %s to count" keeper task content
  | Error msg -> Alcotest.failf "record_progress failed: %s" msg

let started st keeper =
  Patchbay_engine.release_keeper_wakes st ~keeper_name:keeper

let state_rows field st =
  Yojson.Safe.Util.(
    Patchbay_engine.state_to_yojson st |> member field |> to_list)

let row_key row =
  Yojson.Safe.Util.(
    String.concat "/"
      [
        row |> member "patch_id" |> to_string;
        row |> member "cable_id" |> to_string;
        row |> member "subject_key" |> to_string;
      ])

let held_keys st = List.map row_key (state_rows "sample_hold_digests" st)
let pending_keys st = List.map row_key (state_rows "pending_wakes" st)
let names = Alcotest.(list string)

let tool_loop_patch ~wake =
  parse_patch ~id:"tool-loop"
    (Printf.sprintf
       {|
[patch]
name = "Tool loop"

[[cables]]
id = "tool-to-k"
from = "tool:masc_tasks.out.succeeded"
to = "keeper:k.in.inbox"
wake = "%s"

[[cables]]
id = "k-stalled"
from = "keeper:k.out.stalled"
to = "keeper:ops.in.inbox"
wake = "now"
|}
       wake)

(* §7.14: with one pending wake per cable, task-2 would wait on the turn
   task-1 woke, and its owner y would never wake. *)
let test_two_tasks_on_one_cable_each_wake_their_owner () =
  let builders = slug "builders" in
  let patch =
    parse_patch ~id:"owners"
      {|
[patch]
name = "Owners"

[[cables]]
id = "submit-to-owner"
from = "domain:tasks.out.task_submitted"
to = "group:builders.in.route_owner"
wake = "now"

[[cables]]
id = "builders-stalled"
from = "group:builders.out.stalled"
to = "keeper:ops.in.inbox"
wake = "now"
|}
  in
  let owner ~subject_key =
    match subject_key with
    | "task-1" -> Some "x"
    | "task-2" -> Some "y"
    | _ -> None
  in
  let step =
    stepper ~rosters:[ idle_roster builders [ "x"; "y" ] ] ~owner patch
  in
  let st1, fx1 =
    step Patchbay_engine.empty_state (task_submitted ~n:1 ~task:"task-1" ~rev:"r1")
  in
  Alcotest.check names "task-1 wakes its owner x" [ "x" ] (woke fx1);
  let st2, fx2 = step st1 (task_submitted ~n:2 ~task:"task-2" ~rev:"r1") in
  Alcotest.check names "task-2 wakes y while x's wake is pending" [ "y" ]
    (woke fx2);
  Alcotest.check names "two subjects, two pending wakes"
    [ "owners/submit-to-owner/task-1"; "owners/submit-to-owner/task-2" ]
    (pending_keys st2);
  let st3, fx3 =
    step (started st2 "x") (task_submitted ~n:3 ~task:"task-1" ~rev:"r1")
  in
  Alcotest.check names "task-1 again with nothing new stalls at group:builders"
    [ "group:builders" ] (stalls fx3);
  Alcotest.check names "only the stall listener wakes" [ "ops" ] (woke fx3);
  let st4, fx4 = step st3 (task_submitted ~n:4 ~task:"task-2" ~rev:"r1") in
  Alcotest.check names "task-2 still waits on y's turn" [] (woke fx4 @ stalls fx4);
  let st5, fx5 = step st4 (task_submitted ~n:5 ~task:"task-1" ~rev:"r1") in
  Alcotest.check names "the stall of task-1 is announced once" []
    (woke fx5 @ stalls fx5);
  let _, fx6 = step st5 (task_submitted ~n:6 ~task:"task-1" ~rev:"r2") in
  Alcotest.check names "a new revision of task-1 wakes x again" [ "x" ] (woke fx6)

(* §7.14: broadcast and quorum wake several Keepers; the first turn among
   them clears the cable's pending wake. *)
let test_any_woken_member_turn_clears_a_fan_out port () =
  let reviewers = slug "reviewers" in
  let patch =
    parse_patch ~id:"fan-out"
      (Printf.sprintf
         {|
[patch]
name = "Fan out"

[[cables]]
id = "a-to-reviewers"
from = "keeper:a.out.turn_closed"
to = "group:reviewers.in.%s"
wake = "now"
|}
         port)
  in
  let step = stepper ~rosters:[ idle_roster reviewers [ "r1"; "r2" ] ] patch in
  let st1, fx1 = step Patchbay_engine.empty_state (turn_closed ~n:1 ~keeper:"a") in
  Alcotest.check names "a's close wakes both reviewers" [ "r1"; "r2" ] (woke fx1);
  let st2 = counted st1 ~keeper:"a" ~task:"task-1" ~content:"rev-a" in
  let st3, fx3 = step st2 (turn_closed ~n:2 ~keeper:"a") in
  Alcotest.check names "a new value waits while no reviewer has started" []
    (woke fx3 @ stalls fx3);
  let _, fx4 = step (started st3 "r2") (turn_closed ~n:3 ~keeper:"a") in
  Alcotest.check names "r2's turn alone releases the cable" [ "r1"; "r2" ]
    (woke fx4)

(* §7.14 "판정 뒤 hold_update_of 대로 저장 칸을 바꾸고 pending_after 를
   저장한다 ... 한 쓰기로": the state one step returns holds both. *)
let test_the_hold_and_the_pending_wake_are_one_write () =
  let step = stepper (tool_loop_patch ~wake:"now") in
  let st1, _ = step Patchbay_engine.empty_state (tool_succeeded ~n:1) in
  Alcotest.check names "the delivery stores the hold"
    [ "tool-loop/tool-to-k/masc_tasks" ] (held_keys st1);
  Alcotest.check names "and the pending wake, under the same key"
    [ "tool-loop/tool-to-k/masc_tasks" ] (pending_keys st1);
  Alcotest.(check string) "the pending wake waits on k's turn"
    {|{"kind":"turn","keepers":["k"]}|}
    (Yojson.Safe.to_string
       (Yojson.Safe.Util.member "awaiting"
          (List.hd (state_rows "pending_wakes" st1))));
  let restored =
    match
      Patchbay_engine.state_of_yojson (Patchbay_engine.state_to_yojson st1)
    with
    | Ok st -> st
    | Error msg -> Alcotest.failf "state did not read back: %s" msg
  in
  let _, fx2 = step restored (tool_succeeded ~n:2) in
  Alcotest.check names "the written pending wake still holds the cable" []
    (woke fx2 @ stalls fx2);
  let st3 = started st1 "k" in
  Alcotest.check names "k's turn clears the pending wake" [] (pending_keys st3);
  Alcotest.check names "and keeps the hold" (held_keys st1) (held_keys st3)

(* §7.14 "아무 턴에서나 지우므로 막힘 알림이 이를 수 있다": a chat turn of k
   with no progress clears the pending at_tick wake, the same value then
   rings out.stalled once, and k is woken only by the original wake. *)
let test_another_turn_can_announce_the_stall_early () =
  let step = stepper (tool_loop_patch ~wake:"at_tick") in
  let st1, fx1 = step Patchbay_engine.empty_state (tool_succeeded ~n:1) in
  Alcotest.check names "the first call wakes k at the tick" [ "k" ] (woke fx1);
  let chat = started st1 "k" in
  let st2, fx2 = step chat (tool_succeeded ~n:2) in
  Alcotest.check names "after the chat turn the same value stalls at keeper:k"
    [ "keeper:k" ] (stalls fx2);
  Alcotest.check names "only the stall listener wakes" [ "ops" ] (woke fx2);
  let st3, fx3 = step st2 (tool_succeeded ~n:3) in
  let tick_turn = started st3 "k" in
  let _, fx4 = step tick_turn (tool_succeeded ~n:4) in
  Alcotest.check names "the tick turn adds no wake and no second stall" []
    (woke (fx3 @ fx4) @ stalls (fx3 @ fx4));
  Alcotest.(check int) "k was woken once, by the original at_tick wake" 1
    (List.length
       (List.filter (String.equal "k") (woke (fx1 @ fx2 @ fx3 @ fx4))))

(* Cable RFC §6.2-4 routes Patch_stalled past Sample & Hold. A listener still
   wakes once per held value, because the stall itself is announced once per
   value (§7.14 proof 7, empty_loop_announces_stall_at_most_once). *)
let test_a_stall_listener_wakes_once_per_held_value () =
  let step = stepper (tool_loop_patch ~wake:"now") in
  let rec rounds st n ~until acc =
    if n > until then (st, acc)
    else
      let st = started (started st "k") "ops" in
      let st', fx = step st (tool_succeeded ~n) in
      rounds st' (n + 1) ~until (acc @ fx)
  in
  let st6, fx_first = rounds Patchbay_engine.empty_state 1 ~until:6 [] in
  Alcotest.check names "six calls without progress: k once, ops once"
    [ "k"; "ops" ] (woke fx_first);
  let st7 = counted st6 ~keeper:"k" ~task:"task-1" ~content:"rev-a" in
  let _, fx_second = rounds st7 7 ~until:12 [] in
  Alcotest.check names "one new value: k once more, ops once more"
    [ "k"; "ops" ] (woke fx_second)

(* §7.14: at boot no pending mark can be trusted to have a wake on its way,
   so all of them clear; the holds stay. *)
let test_boot_clears_every_pending_wake_and_keeps_the_holds () =
  let step = stepper (tool_loop_patch ~wake:"at_tick") in
  let st1, _ = step Patchbay_engine.empty_state (tool_succeeded ~n:1) in
  let booted = Patchbay_engine.release_all_wakes st1 in
  Alcotest.check names "no pending wake after boot" [] (pending_keys booted);
  Alcotest.check names "the holds survive boot" (held_keys st1) (held_keys booted);
  let st2, fx2 = step booted (tool_succeeded ~n:2) in
  Alcotest.check names "the same value now stalls instead of waiting"
    [ "keeper:k" ] (stalls fx2);
  let st3 = counted st2 ~keeper:"k" ~task:"task-1" ~content:"rev-a" in
  let _, fx3 = step st3 (tool_succeeded ~n:3) in
  Alcotest.check names "a new value wakes k" [ "k" ] (woke fx3)

(* §7.14 "깨우기가 버려졌을 때": throwing away a group inbox clears the pending
   wakes that waited on its items and leaves the other groups' alone. *)
let test_a_thrown_away_group_inbox_clears_its_pending_wakes () =
  let reviewers = slug "reviewers" in
  let testers = slug "testers" in
  let patch =
    parse_patch ~id:"queues"
      {|
[patch]
name = "Queues"

[[cables]]
id = "tool-to-reviewers"
from = "tool:masc_tasks.out.succeeded"
to = "group:reviewers.in.dispatch_one"
wake = "now"

[[cables]]
id = "tool-to-testers"
from = "tool:masc_tasks.out.succeeded"
to = "group:testers.in.dispatch_one"
wake = "now"
|}
  in
  let step =
    stepper
      ~rosters:[ busy_roster reviewers [ "r1" ]; busy_roster testers [ "t1" ] ]
      patch
  in
  let st1, fx1 = step Patchbay_engine.empty_state (tool_succeeded ~n:1) in
  Alcotest.check names "both busy groups queue the call"
    [ "reviewers"; "testers" ]
    (List.sort String.compare (queued fx1));
  let st2 = Patchbay_engine.discard_group_inbox st1 ~group_id:reviewers in
  Alcotest.(check int) "the reviewers' inbox is empty" 0
    (List.length (Patchbay_engine.group_inbox st2 ~group_id:reviewers));
  Alcotest.(check int) "the testers' inbox keeps its item" 1
    (List.length (Patchbay_engine.group_inbox st2 ~group_id:testers));
  Alcotest.check names "only the testers' pending wake is left"
    [ "queues/tool-to-testers/masc_tasks" ]
    (pending_keys st2);
  let st3 = counted st2 ~keeper:"k" ~task:"task-1" ~content:"rev-a" in
  let _, fx3 = step st3 (tool_succeeded ~n:2) in
  Alcotest.check names "a new value queues for the reviewers only"
    [ "reviewers" ] (queued fx3)

let woke_with effects =
  List.filter_map
    (function
      | Patchbay_engine.Wake_keeper { keeper_name; envelope; _ } ->
          Some (keeper_name ^ "<" ^ envelope.event_id ^ ">")
      | Patchbay_engine.Enqueued_group_inbox _
      | Patchbay_engine.Emit_derived_trigger _
      | Patchbay_engine.Quorum_understaffed _
      | Patchbay_engine.Trigger_addon_refresh _
      | Patchbay_engine.Trigger_addon_act _
      | Patchbay_engine.Trigger_fusion_deliberate _ ->
          None)
    effects

let review_patch ~exclude_actor =
  parse_patch ~id:"review"
    (Printf.sprintf
       {|
[patch]
name = "Review"

[[cables]]
id = "submit-to-review"
from = "domain:tasks.out.task_submitted"
to = "group:g.in.dispatch_one"
wake = "now"
exclude_actor = %b
|}
       exclude_actor)

(* The roster a routing reads can be older than a member's idle drain: the
   submit is queued while a and b look busy, after both already went idle.
   Without help the item waits for an idle drain that already happened, and
   its pending wake holds the cable. The next routing into the group finds a
   idle and hands it the waiting item. *)
let test_routing_hands_a_waiting_item_to_an_idle_member () =
  let g = slug "g" in
  let patch = review_patch ~exclude_actor:false in
  let busy = stepper ~rosters:[ busy_roster g [ "a"; "b" ] ] patch in
  let idle = stepper ~rosters:[ idle_roster g [ "a"; "b" ] ] patch in
  let st1, fx1 =
    busy Patchbay_engine.empty_state (task_submitted ~n:1 ~task:"task-1" ~rev:"rev-1")
  in
  Alcotest.check names "everyone busy: the submit waits" [] (woke fx1);
  let st2, fx2 = idle st1 (task_submitted ~n:2 ~task:"task-1" ~rev:"rev-2") in
  Alcotest.check names "a takes the waiting submit; rev-2 waits on a's turn"
    [ "a<submit-1>" ] (woke_with fx2);
  Alcotest.(check int) "the inbox is empty" 0
    (List.length (Patchbay_engine.group_inbox st2 ~group_id:g));
  let _, fx3 =
    idle (started st2 "a") (task_submitted ~n:3 ~task:"task-1" ~rev:"rev-3")
  in
  Alcotest.(check int) "after a's turn starts a new revision wakes a member" 1
    (List.length (woke fx3))

(* When no member can take the envelope, the cable delivers nothing, as a
   broadcast with no eligible member does: no item waits for a member that
   does not exist, and no pending wake holds the cable. *)
let test_a_group_nobody_can_take_from_holds_nothing () =
  let g = slug "g" in
  let submit n = task_submitted ~n ~task:"task-1" ~rev:"rev-1" in
  let check label ~exclude_actor rosters =
    let step = stepper ~rosters (review_patch ~exclude_actor) in
    let st1, fx1 = step Patchbay_engine.empty_state (submit 1) in
    Alcotest.check names (label ^ ": nobody is woken") [] (woke fx1);
    Alcotest.check names (label ^ ": nothing is queued") [] (queued fx1);
    Alcotest.check names (label ^ ": nothing waits") [] (pending_keys st1);
    Alcotest.check names (label ^ ": nothing is held") [] (held_keys st1);
    Alcotest.(check int) (label ^ ": the inbox stays empty") 0
      (List.length (Patchbay_engine.group_inbox st1 ~group_id:g))
  in
  check "an empty group" ~exclude_actor:false [ idle_roster g [] ];
  check "a deleted group" ~exclude_actor:false [];
  check "only the excluded actor" ~exclude_actor:true [ idle_roster g [ "author" ] ]

let () =
  Alcotest.run "patchbay_pending_wake"
    [
      ( "pending wake",
        [
          Alcotest.test_case "two Tasks on one cable each wake their owner"
            `Quick test_two_tasks_on_one_cable_each_wake_their_owner;
          Alcotest.test_case "any woken member's turn clears a broadcast"
            `Quick
            (test_any_woken_member_turn_clears_a_fan_out "broadcast");
          Alcotest.test_case "any woken member's turn clears a quorum" `Quick
            (test_any_woken_member_turn_clears_a_fan_out "quorum:2");
          Alcotest.test_case "the hold and the pending wake are one write"
            `Quick test_the_hold_and_the_pending_wake_are_one_write;
          Alcotest.test_case "another turn can announce the stall early"
            `Quick test_another_turn_can_announce_the_stall_early;
          Alcotest.test_case "a stall listener wakes once per held value"
            `Quick test_a_stall_listener_wakes_once_per_held_value;
          Alcotest.test_case "boot clears every pending wake, keeps the holds"
            `Quick test_boot_clears_every_pending_wake_and_keeps_the_holds;
          Alcotest.test_case "a thrown-away group inbox clears its pending wakes"
            `Quick test_a_thrown_away_group_inbox_clears_its_pending_wakes;
          Alcotest.test_case "routing hands a waiting item to an idle member"
            `Quick test_routing_hands_a_waiting_item_to_an_idle_member;
          Alcotest.test_case "a group nobody can take from holds nothing"
            `Quick test_a_group_nobody_can_take_from_holds_nothing;
        ] );
    ]

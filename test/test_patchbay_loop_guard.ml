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

(* The Join loop of cable RFC §6.2-5, as written there: both slots carry
   c's turn_closed (subject c), one of them through the Gate check. *)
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

[[utilities]]
id = "check"
kind = "gate"
gate = "approval_clear"

[[cables]]
id = "closed-a"
from = "keeper:c.out.turn_closed"
to = "utility:pair.in.slot:a"

[[cables]]
id = "closed-check"
from = "keeper:c.out.turn_closed"
to = "utility:check.in.trigger"

[[cables]]
id = "check-b"
from = "utility:check.out.fire"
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

let approved ~n ~task ~verification =
  Patchbay_producer.envelope
    (Patchbay_producer.Verdict_given
       {
         event_id = Printf.sprintf "verdict-%d" n;
         task_id = task;
         verification_id = verification;
         verdict = Patchbay_signal.Verdict_approved;
         producer = Some "author";
         actor = Some "verifier";
       })

(* Cable RFC §6.2-5: a Join that several events meet in is built from events
   with one subject, such as one Task's task_submitted and verdict_approved. *)
let test_a_join_of_one_tasks_submit_and_approval () =
  let patch =
    parse_patch ~id:"submit-approve"
      {|
[patch]
name = "Submit and approve"

[[utilities]]
id = "pair"
kind = "join"
slots = ["submitted", "approved"]

[[cables]]
id = "submitted-in"
from = "domain:tasks.out.task_submitted"
to = "utility:pair.in.slot:submitted"

[[cables]]
id = "approved-in"
from = "domain:verifier.out.verdict_approved"
to = "utility:pair.in.slot:approved"

[[cables]]
id = "pair-to-lead"
from = "utility:pair.out.fire"
to = "keeper:lead.in.inbox"
wake = "now"
|}
  in
  let step = stepper patch in
  let pair st ~n ~task ~rev ~verification =
    let st, fx1 = step st (task_submitted ~n ~task ~rev) in
    let st, fx2 = step st (approved ~n ~task ~verification) in
    (st, fx1 @ fx2)
  in
  let st1, fx1 =
    pair Patchbay_engine.empty_state ~n:1 ~task:"task-1" ~rev:"r1"
      ~verification:"v1"
  in
  Alcotest.check names "task-1 submitted and approved wakes lead" [ "lead" ]
    (woke fx1);
  let st2, fx2 = pair st1 ~n:2 ~task:"task-2" ~rev:"r1" ~verification:"v2" in
  Alcotest.check names "task-2 wakes lead too: another subject, another hold"
    [ "lead" ] (woke fx2);
  let st3, fx3 =
    pair (started st2 "lead") ~n:3 ~task:"task-1" ~rev:"r1" ~verification:"v1"
  in
  Alcotest.check names "the same pair again stalls at keeper:lead"
    [ "keeper:lead" ] (stalls fx3);
  Alcotest.check names "and wakes nobody" [] (woke fx3);
  let _, fx4 = pair st3 ~n:4 ~task:"task-1" ~rev:"r2" ~verification:"v3" in
  Alcotest.check names "a new revision approved again wakes lead" [ "lead" ]
    (woke fx4)

let kept_rows st =
  Yojson.Safe.Util.(
    Patchbay_engine.state_to_yojson st
    |> member "progress" |> member "last_contents" |> to_list)

let kept_task_rows st = List.length (kept_rows st)

(* RFC-patchbay-stages §7.5 compares content per (Keeper, kind, ref id). A
   Board post id is new every time, so its content is counted and not kept;
   a Task's content is kept until the Task ends. *)
let test_board_posts_always_count_and_ended_tasks_are_forgotten () =
  let post st ~id ~content =
    match
      Patchbay_engine.record_progress st ~keeper_name:"k"
        ~kind:Patchbay_progress.Board_post ~ref_id:id ~content_digest:content
    with
    | Ok (st', Patchbay_wake_laws.Count_progress) -> st'
    | Ok (_, Patchbay_wake_laws.Skip_progress) ->
        Alcotest.failf "post %s was not counted" id
    | Error msg -> Alcotest.failf "record_progress failed: %s" msg
  in
  let st1 = post Patchbay_engine.empty_state ~id:"post-1" ~content:"c1" in
  let st2 = post st1 ~id:"post-1" ~content:"c1" in
  Alcotest.(check int) "Board posts keep no content row" 0 (kept_task_rows st2);
  let st3 = counted st2 ~keeper:"k" ~task:"task-1" ~content:"rev-a" in
  Alcotest.(check int) "an open Task keeps its content row" 1 (kept_task_rows st3);
  Alcotest.(check (list string)) "the row names its kind and ref id"
    [ "task:task-1" ]
    (List.map
       (fun row ->
         Yojson.Safe.Util.(
           (member "kind" row |> to_string) ^ ":" ^ (member "ref_id" row |> to_string)))
       (kept_rows st3));
  let st4 = Patchbay_engine.forget_task_progress st3 ~task_id:"task-1" in
  Alcotest.(check int) "an ended Task drops it" 0 (kept_task_rows st4);
  Alcotest.(check string) "forgetting keeps k's progress digest"
    (Yojson.Safe.to_string
       (Yojson.Safe.Util.member "progress" (Patchbay_engine.state_to_yojson st3)
       |> Yojson.Safe.Util.member "keepers"))
    (Yojson.Safe.to_string
       (Yojson.Safe.Util.member "progress" (Patchbay_engine.state_to_yojson st4)
       |> Yojson.Safe.Util.member "keepers"))

(* Two cables from a into b block on the same value in one step. Both holds
   are marked, and out.stalled sends one notice: a group listening on it
   wakes one member, not two. *)
let test_two_blocked_cables_send_one_stall () =
  let ops = slug "ops" in
  let patch =
    parse_patch ~id:"two-cables"
      {|
[patch]
name = "Two cables"

[[cables]]
id = "closed-to-b"
from = "keeper:a.out.turn_closed"
to = "keeper:b.in.inbox"
wake = "now"

[[cables]]
id = "all-to-b"
from = "keeper:a.out.all"
to = "keeper:b.in.inbox"
wake = "now"

[[cables]]
id = "b-stalled"
from = "keeper:b.out.stalled"
to = "group:ops.in.dispatch_one"
wake = "now"
|}
  in
  let rosters : Patchbay_engine.group_roster list =
    [
      {
        group_id = ops;
        members =
          [ ("o1", Patchbay_engine.Member_idle); ("o2", Patchbay_engine.Member_idle) ];
      };
    ]
  in
  let step = stepper ~rosters patch in
  let st1, fx1 = step Patchbay_engine.empty_state (turn_closed ~n:1 ~keeper:"a") in
  Alcotest.check names "a's close wakes b once" [ "b" ] (woke fx1);
  let st2, fx2 = step (started st1 "b") (turn_closed ~n:2 ~keeper:"a") in
  Alcotest.check names "both cables block, one notice" [ "keeper:b" ] (stalls fx2);
  Alcotest.(check int) "one ops member wakes" 1 (List.length (woke fx2));
  let _, fx3 = step st2 (turn_closed ~n:3 ~keeper:"a") in
  Alcotest.check names "both holds are marked announced" [] (stalls fx3 @ woke fx3)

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
      ~cable_id:"tool-to-k" ~subject_key:"masc_tasks" ~actor:(Some "k")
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

let test_the_targets_own_progress_wakes_it_again () =
  let patch =
    parse_patch ~id:"target"
      {|
[patch]
name = "Target"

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
  Alcotest.check names "nothing new stalls at keeper:b" [ "keeper:b" ] (stalls fx2);
  let st3 = counted (started st2 "b") ~keeper:"b" ~task:"task-1" ~content:"rev-b" in
  let _, fx3 = step st3 (turn_closed ~n:3 ~keeper:"a") in
  Alcotest.check names "b's own progress wakes b without a's" [ "b" ] (woke fx3)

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
  Alcotest.(check int) "and queues nothing for it" 0
    (List.length (Patchbay_engine.group_inbox st5 ~group_id:reviewers));
  let idle = stepper ~rosters:(roster Patchbay_engine.Member_idle) patch in
  let _, fx6 = idle (started st5 "r2") (tool_succeeded ~n:4 ~keeper:"k") in
  Alcotest.(check int) "r2's turn releases the cable" 1 (List.length (woke fx6))

let reviewers_tool_patch =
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

let busy_reviewers () =
  let reviewers = slug "reviewers" in
  let rosters : Patchbay_engine.group_roster list =
    [
      {
        group_id = reviewers;
        members =
          [ ("r1", Patchbay_engine.Member_busy); ("r2", Patchbay_engine.Member_busy) ];
      };
    ]
  in
  (reviewers, stepper ~rosters reviewers_tool_patch)

let test_a_drained_item_releases_only_the_wait_on_it () =
  let reviewers, busy = busy_reviewers () in
  let inbox st = List.length (Patchbay_engine.group_inbox st ~group_id:reviewers) in
  let st1, _ = busy Patchbay_engine.empty_state (tool_succeeded ~n:1 ~keeper:"k") in
  (* A restart forgets the wait on the first item and keeps the item. *)
  let st2 = counted (Patchbay_engine.release_all_wakes st1) ~keeper:"k" ~task:"task-1" ~content:"rev-a" in
  let st3, _ = busy st2 (tool_succeeded ~n:2 ~keeper:"k") in
  Alcotest.(check int) "two items wait for the same cable and subject" 2 (inbox st3);
  let st4, drained =
    Patchbay_engine.drain_group_on_member_idle ~group_id:reviewers
      ~keeper_name:"r1" st3
  in
  Alcotest.check names "r1 takes the first item" [ "r1" ] (woke (Option.to_list drained));
  let st5 = counted (started st4 "r1") ~keeper:"k" ~task:"task-2" ~content:"rev-b" in
  let st6, fx6 = busy st5 (tool_succeeded ~n:3 ~keeper:"k") in
  Alcotest.check names "the cable still waits on the second item" [] (woke fx6);
  Alcotest.(check int) "so nothing more is queued" 1 (inbox st6)

let mentions ~fragment msg =
  let n = String.length fragment and m = String.length msg in
  let rec at i = i + n <= m && (String.equal (String.sub msg i n) fragment || at (i + 1)) in
  at 0

let test_the_decoder_refuses_waits_nothing_can_end () =
  let _, busy = busy_reviewers () in
  let st, _ = busy Patchbay_engine.empty_state (tool_succeeded ~n:1 ~keeper:"k") in
  let fields =
    match Patchbay_engine.state_to_yojson st with
    | `Assoc fields -> fields
    | _ -> Alcotest.fail "the state is not an object"
  in
  let with_field name value =
    `Assoc (List.map (fun (k, v) -> if String.equal k name then (k, value) else (k, v)) fields)
  in
  let refused label ~fragment json =
    match Patchbay_engine.state_of_yojson json with
    | Ok _ -> Alcotest.failf "%s: the state was accepted" label
    | Error msg ->
        if not (mentions ~fragment msg) then
          Alcotest.failf "%s: refused for another reason: %s" label msg
  in
  let queued_twice =
    match List.assoc_opt "group_inboxes" fields with
    | Some (`List [ `Assoc [ ("group_id", gid); ("items", `List [ item ]) ] ]) ->
        `List [ `Assoc [ ("group_id", gid); ("items", `List [ item; item ]) ] ]
    | Some _ | None -> Alcotest.fail "expected one inbox with one item"
  in
  refused "a wake without the value it delivered" ~fragment:"no held value"
    (with_field "sample_hold_digests" (`List []));
  refused "a wake on an item that is not queued" ~fragment:"holds no such item"
    (with_field "group_inboxes" (`List []));
  refused "the same item queued twice" ~fragment:"duplicate item_id"
    (with_field "group_inboxes" queued_twice);
  (* The next item takes number next_seq, so a next_seq at or below a queued
     item's number would queue a second item under that item's id. *)
  refused "a next_seq that does not pass a queued item" ~fragment:"next_seq 1"
    (with_field "next_seq" (`Int 1));
  let renamed =
    match List.assoc_opt "group_inboxes" fields with
    | Some
        (`List
           [ `Assoc [ ("group_id", gid); ("items", `List [ `Assoc item_fields ]) ] ])
      ->
        `List
          [
            `Assoc
              [
                ("group_id", gid);
                ( "items",
                  `List
                    [
                      `Assoc
                        (List.map
                           (fun (k, v) ->
                             if String.equal k "item_id" then (k, `String "item-1")
                             else (k, v))
                           item_fields);
                    ] );
              ];
          ]
    | Some _ | None -> Alcotest.fail "expected one inbox with one item"
  in
  let released =
    match Patchbay_engine.state_to_yojson (Patchbay_engine.release_all_wakes st) with
    | `Assoc released_fields ->
        `Assoc
          (List.map
             (fun (k, v) -> if String.equal k "group_inboxes" then (k, renamed) else (k, v))
             released_fields)
    | _ -> Alcotest.fail "the state is not an object"
  in
  refused "an item id the engine never writes" ~fragment:"not an id" released

(* A kept row carries its kind as a tag, so a kind added later reads without
   a new state version. A kind whose content is never kept has no row. *)
let test_a_kept_row_names_a_kind_that_keeps_content () =
  let keeper_row =
    `Assoc
      [
        ("keeper_name", `String "k");
        ("digest", `String Patchbay_progress.empty_digest);
      ]
  in
  let progress rows =
    `Assoc [ ("keepers", `List [ keeper_row ]); ("last_contents", `List rows) ]
  in
  let row kind =
    `Assoc
      [
        ("keeper_name", `String "k");
        ("kind", `String kind);
        ("ref_id", `String "x-1");
        ("digest", `String "c1");
      ]
  in
  (match Patchbay_progress.of_yojson (progress [ row "task" ]) with
  | Ok _ -> ()
  | Error msg -> Alcotest.failf "a task row was refused: %s" msg);
  let refused label ~fragment json =
    match Patchbay_progress.of_yojson json with
    | Ok _ -> Alcotest.failf "%s: the row was accepted" label
    | Error msg ->
        if not (mentions ~fragment msg) then
          Alcotest.failf "%s: refused for another reason: %s" label msg
  in
  refused "a Board post row" ~fragment:"never kept" (progress [ row "board_post" ]);
  refused "an unknown kind" ~fragment:"unknown kind"
    (progress [ row "goal_measurement" ])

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
          Alcotest.test_case "a Join of one Task's submit and approval" `Quick
            test_a_join_of_one_tasks_submit_and_approval;
          Alcotest.test_case "Board posts count, ended Tasks are forgotten"
            `Quick test_board_posts_always_count_and_ended_tasks_are_forgotten;
          Alcotest.test_case "two blocked cables send one stall" `Quick
            test_two_blocked_cables_send_one_stall;
          Alcotest.test_case "count to five through a gate" `Quick
            test_count_to_five_through_a_gate;
          Alcotest.test_case "a pending wake coalesces" `Quick
            test_a_pending_wake_coalesces;
          Alcotest.test_case "carry blocks without announcing" `Quick
            test_carry_blocks_without_announcing;
          Alcotest.test_case "one-way flow wakes on source progress" `Quick
            test_one_way_flow_wakes_on_source_progress;
          Alcotest.test_case "the target's own progress wakes it again" `Quick
            test_the_targets_own_progress_wakes_it_again;
          Alcotest.test_case "a drained item releases only the wait on it"
            `Quick test_a_drained_item_releases_only_the_wait_on_it;
          Alcotest.test_case "the decoder refuses waits nothing can end"
            `Quick test_the_decoder_refuses_waits_nothing_can_end;
          Alcotest.test_case "all_idle compares the group progress" `Quick
            test_all_idle_compares_the_group_progress;
          Alcotest.test_case "a queued wake waits on the member who takes it"
            `Quick test_a_queued_wake_waits_on_the_member_who_takes_it;
          Alcotest.test_case "state v3 round trip, v2 refused" `Quick
            test_state_v3_round_trip_and_v2_refusal;
          Alcotest.test_case "a kept row names a kind that keeps content"
            `Quick test_a_kept_row_names_a_kind_that_keeps_content;
        ] );
    ]

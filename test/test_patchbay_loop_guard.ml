(* A saved patch whose Keepers wake each other without leaving anything new
   stops after one round, says so once on out.stalled, and runs again when
   progress appears (RFC-a-patch-cable-connects-named-jacks-across-modules
   §6.2, RFC-patchbay-stages-first-class-modules-across-bays §7.5). *)

(* The producer's envelope for [event]; a refusal fails the test. *)
let produced event =
  match Patchbay_producer.envelope event with
  | Ok envelope -> envelope
  | Error detail -> Alcotest.failf "the producer refused the event: %s" detail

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
      | Patchbay_engine.Announce_stall _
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
      | Patchbay_engine.Announce_stall { envelope = { source; _ }; _ } ->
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

(* Where each wake the engine sent stands, as the runtime reads it from
   schedules and Keeper queues ([Patchbay_wake_guard.wake_fates]). A wake is
   a Keeper and a wake id. A [now] wake waits in its Keeper's queue and an
   [at_tick] wake waits for the tick that queues it. A turn takes what the
   queue holds. A lost wake ended without a turn. A wake the world never saw
   was never sent. *)
type wake_world = {
  scheduled : (string * string, unit) Hashtbl.t;
  queued : (string * string, unit) Hashtbl.t;
  taken : (string * string, unit) Hashtbl.t;
  ended : (string * string, unit) Hashtbl.t;
}

let wake_world () =
  {
    scheduled = Hashtbl.create 8;
    queued = Hashtbl.create 8;
    taken = Hashtbl.create 8;
    ended = Hashtbl.create 8;
  }

let world_fates w : Patchbay_wake_guard.wake_fates =
 fun ~keeper_name ~wake_id ->
  let key = (keeper_name, wake_id) in
  if Hashtbl.mem w.taken key then Patchbay_wake_guard.Wake_taken
  else if Hashtbl.mem w.queued key || Hashtbl.mem w.scheduled key then
    Patchbay_wake_guard.Wake_waits
  else if Hashtbl.mem w.ended key then
    Patchbay_wake_guard.Wake_ended_without_turn
  else Patchbay_wake_guard.Wake_never_sent

let world_sent w effects =
  List.iter
    (function
      | Patchbay_engine.Wake_keeper { keeper_name; wake; wake_id; _ } -> (
          let key = (keeper_name, wake_id) in
          match wake with
          | Patchbay_first_class.Wake_now -> Hashtbl.replace w.queued key ()
          | Patchbay_first_class.Wake_at_tick -> Hashtbl.replace w.scheduled key ()
          | Patchbay_first_class.Wake_carry -> ())
      | Patchbay_engine.Enqueued_group_inbox _
      | Patchbay_engine.Announce_stall _
      | Patchbay_engine.Emit_derived_trigger _
      | Patchbay_engine.Quorum_understaffed _
      | Patchbay_engine.Trigger_addon_refresh _
      | Patchbay_engine.Trigger_addon_act _
      | Patchbay_engine.Trigger_fusion_deliberate _ ->
          ())
    effects

(* Each pair of [keeper] in [src] leaves it, for [dst] if there is one. *)
let move ~src ~dst keeper =
  Hashtbl.fold
    (fun ((name, _) as key) () acc ->
      if String.equal name keeper then key :: acc else acc)
    src []
  |> List.iter (fun key ->
         Hashtbl.remove src key;
         Option.iter (fun dst -> Hashtbl.replace dst key ()) dst)

(* A turn of [keeper] starts and takes every wake its queue holds. *)
let turn_starts w keeper = move ~src:w.queued ~dst:(Some w.taken) keeper

(* The tick comes for [keeper]: its at_tick wakes join its queue. *)
let tick w keeper = move ~src:w.scheduled ~dst:(Some w.queued) keeper

(* The state a step reads as [keeper]'s turn starts. The state itself does
   not change: the next step reads the world. *)
let started w st keeper =
  turn_starts w keeper;
  st

let stepper ~world ?(rosters = []) ?(owner = fun ~subject_key:_ -> None) patch =
  fun st env ->
    let st', fx =
      Patchbay_engine.step_trigger ~wakes:(world_fates world) ~patches:[ patch ]
        ~eval_gate:(fun _ -> true) ~rosters ~owner_of_subject:owner st env
    in
    world_sent world fx;
    (st', fx)

let drain ~world ?(rosters = []) ~group_id ~keeper_name st =
  let st', drained =
    Patchbay_engine.drain_group_on_member_idle ~wakes:(world_fates world)
      ~rosters ~group_id ~keeper_name st
  in
  world_sent world drained;
  (st', drained)

let tool_succeeded ~n ~keeper =
  produced
    (Patchbay_producer.Tool_settled
       {
         event_id = Printf.sprintf "tool-%d" n;
         tool_name = "masc_tasks";
         outcome = Patchbay_producer.Succeeded;
         actor = Some keeper;
       })

let turn_closed ~n ~keeper =
  produced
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
  let world = wake_world () in
  let step = stepper ~world tool_loop_patch in
  let st1, fx1 = step Patchbay_engine.empty_state (tool_succeeded ~n:1 ~keeper:"k") in
  Alcotest.check names "first call wakes k" [ "k" ] (woke fx1);
  Alcotest.check names "no stall yet" [] (stalls fx1);
  let st2, fx2 = step (started world st1 "k") (tool_succeeded ~n:2 ~keeper:"k") in
  Alcotest.check names "second call without progress stalls at keeper:k"
    [ "keeper:k" ] (stalls fx2);
  Alcotest.check names "only the stall listener wakes" [ "ops" ] (woke fx2);
  let rec quiet st n =
    if n > 5 then st
    else
      let st', fx = step (started world st "k") (tool_succeeded ~n ~keeper:"k") in
      Alcotest.check names (Printf.sprintf "call %d: no stall again" n) [] (stalls fx);
      Alcotest.check names (Printf.sprintf "call %d: nobody wakes" n) [] (woke fx);
      quiet st' (n + 1)
  in
  let st6 = quiet st2 3 in
  let st7 = counted st6 ~keeper:"k" ~task:"task-1" ~content:"rev-a" in
  let _, fx7 = step st7 (tool_succeeded ~n:7 ~keeper:"k") in
  Alcotest.check names "progress wakes k again" [ "k" ] (woke fx7)

let test_progress_before_the_event_keeps_looping () =
  let world = wake_world () in
  let step = stepper ~world tool_loop_patch in
  let st1, _ = step Patchbay_engine.empty_state (tool_succeeded ~n:1 ~keeper:"k") in
  let st2 = counted (started world st1 "k") ~keeper:"k" ~task:"task-1" ~content:"rev-a" in
  let st3, fx3 = step st2 (tool_succeeded ~n:2 ~keeper:"k") in
  Alcotest.check names "new Task content wakes k" [ "k" ] (woke fx3);
  let st4, skipped = progress (started world st3 "k") ~keeper:"k" ~task:"task-1" ~content:"rev-a" in
  Alcotest.(check bool) "the same content is not counted twice" true
    (match skipped with
    | Patchbay_wake_laws.Skip_progress -> true
    | Patchbay_wake_laws.Count_progress -> false);
  let st5, fx5 = step st4 (tool_succeeded ~n:3 ~keeper:"k") in
  Alcotest.check names "repeated content stalls" [ "keeper:k" ] (stalls fx5);
  let st6 = counted (started world st5 "k") ~keeper:"k" ~task:"task-1" ~content:"rev-b" in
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
  let world = wake_world () in
  let step = stepper ~world patch in
  let st1, fx1 = step Patchbay_engine.empty_state (turn_closed ~n:1 ~keeper:"c") in
  Alcotest.check names "the released pair wakes c" [ "c" ] (woke fx1);
  let st2, fx2 = step (started world st1 "c") (turn_closed ~n:2 ~keeper:"c") in
  Alcotest.check names "an empty round stalls at keeper:c" [ "keeper:c" ] (stalls fx2);
  Alcotest.check names "nobody wakes" [] (woke fx2);
  let st3, fx3 = step (started world st2 "c") (turn_closed ~n:3 ~keeper:"c") in
  Alcotest.check names "the stall is announced once" [] (stalls fx3);
  Alcotest.check names "still nobody wakes" [] (woke fx3);
  let st4 = counted (started world st3 "c") ~keeper:"c" ~task:"task-9" ~content:"rev-1" in
  let _, fx4 = step st4 (turn_closed ~n:4 ~keeper:"c") in
  Alcotest.check names "progress releases the pair into c again" [ "c" ] (woke fx4)

(* Submit number [n] of [task], with content of its own: only submit [n]
   read again repeats a value. *)
let task_submitted ~n ~task =
  produced
    (Patchbay_producer.Task_moved
       {
         event_id = Printf.sprintf "submit-%d" n;
         task_id = task;
         move = Patchbay_producer.Submitted;
         revision_digest = Printf.sprintf "content-%d" n;
         actor = Some "author";
       })

let approved ~n ~task ~verification =
  produced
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
  let world = wake_world () in
  let step = stepper ~world patch in
  (* [again] gives the events new ids with the same content: the same ids
     would be a replay, held back quietly. *)
  let pair ?(again = "") st ~n ~task ~verification =
    let under_new_id (env : Patchbay_signal.trigger_envelope) =
      { env with event_id = env.event_id ^ again }
    in
    let st, fx1 = step st (under_new_id (task_submitted ~n ~task)) in
    let st, fx2 = step st (under_new_id (approved ~n ~task ~verification)) in
    (st, fx1 @ fx2)
  in
  let st1, fx1 =
    pair Patchbay_engine.empty_state ~n:1 ~task:"task-1" ~verification:"v1"
  in
  Alcotest.check names "task-1 submitted and approved wakes lead" [ "lead" ]
    (woke fx1);
  let st2, fx2 = pair st1 ~n:2 ~task:"task-2" ~verification:"v2" in
  Alcotest.check names "task-2 wakes lead too: another subject, another hold"
    [ "lead" ] (woke fx2);
  let st3, fx3 =
    pair ~again:"-again" (started world st2 "lead") ~n:1 ~task:"task-1"
      ~verification:"v1"
  in
  Alcotest.check names "the same pair sent again stalls at keeper:lead"
    [ "keeper:lead" ] (stalls fx3);
  Alcotest.check names "and wakes nobody" [] (woke fx3);
  let _, fx4 = pair st3 ~n:4 ~task:"task-1" ~verification:"v3" in
  Alcotest.check names "a new submit approved again wakes lead" [ "lead" ]
    (woke fx4)

(* Every id the engine makes (a Join release, a stall notice, an inbox item)
   is read from the envelope it names, not counted. After the state lost its
   rows, the envelopes a later boot numbers anew get ids no earlier envelope
   had, and an envelope routed again, as a replayed add-on signal is, gets the
   ids it had before. A counter would start again at one after the reset and
   hand out ids already used. *)
let test_engine_ids_are_read_from_the_envelopes_they_name () =
  let patch =
    parse_patch ~id:"ids"
      {|
[patch]
name = "Ids"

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
id = "pair-to-reviewers"
from = "utility:pair.out.fire"
to = "group:reviewers.in.dispatch_one"
wake = "now"

[[cables]]
id = "tool-to-k"
from = "tool:masc_tasks.out.succeeded"
to = "keeper:k.in.inbox"
wake = "now"
|}
  in
  let rosters : Patchbay_engine.group_roster list =
    [ { group_id = slug "reviewers"; members = [ ("r1", Patchbay_engine.Member_busy) ]; reading = Patchbay_engine.Every_member_read } ]
  in
  let ids effects =
    List.filter_map
      (function
        | Patchbay_engine.Emit_derived_trigger env -> Some ("barrier", env.event_id)
        | Patchbay_engine.Announce_stall { envelope; _ } ->
            Some ("stall", envelope.event_id)
        | Patchbay_engine.Enqueued_group_inbox item ->
            Some
              ( "inbox",
                Patchbay_engine.inbox_item_id ~group_id:item.group_id
                  ~event_id:item.envelope.event_id )
        | Patchbay_engine.Wake_keeper _
        | Patchbay_engine.Quorum_understaffed _
        | Patchbay_engine.Trigger_addon_refresh _
        | Patchbay_engine.Trigger_addon_act _
        | Patchbay_engine.Trigger_fusion_deliberate _ ->
            None)
      effects
    |> List.sort compare
  in
  (* From an empty state: a Task's submit and approval release the pair into
     a busy group, and the tool loop stalls at its second call. [boot] numbers
     the envelopes, as a boot nonce does. *)
  let round ~boot =
    let world = wake_world () in
    let step = stepper ~world ~rosters patch in
    let n k = boot + k in
    let st, fx1 = step Patchbay_engine.empty_state (task_submitted ~n:(n 1) ~task:"task-1") in
    let st, fx2 = step st (approved ~n:(n 2) ~task:"task-1" ~verification:"v1") in
    let st, fx3 = step st (tool_succeeded ~n:(n 3) ~keeper:"k") in
    let _, fx4 = step (started world st "k") (tool_succeeded ~n:(n 4) ~keeper:"k") in
    ids (fx1 @ fx2 @ fx3 @ fx4)
  in
  let first = round ~boot:0 in
  Alcotest.(check (list string)) "a release, an inbox item and a stall"
    [ "barrier"; "inbox"; "stall" ] (List.map fst first);
  let after_reset = round ~boot:100 in
  List.iter
    (fun (kind, id) ->
      Alcotest.(check bool)
        (Printf.sprintf "the %s id %s is new after the reset" kind id)
        false
        (List.exists (fun (_, earlier) -> String.equal earlier id) first))
    after_reset;
  Alcotest.(check (list (pair string string)))
    "the same envelopes read again make the same ids" first (round ~boot:0)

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
        reading = Patchbay_engine.Every_member_read;
      };
    ]
  in
  let world = wake_world () in
  let step = stepper ~world ~rosters patch in
  let cable_ids (first, others) =
    List.map
      (fun (src : Patchbay_engine.cable_source) -> src.cable_id)
      (first :: others)
  in
  let woken_by effects =
    List.concat_map
      (function
        | Patchbay_engine.Wake_keeper { keeper_name = "b"; sources; _ } ->
            cable_ids sources
        | Patchbay_engine.Wake_keeper _
        | Patchbay_engine.Enqueued_group_inbox _
        | Patchbay_engine.Announce_stall _
        | Patchbay_engine.Emit_derived_trigger _
        | Patchbay_engine.Quorum_understaffed _
        | Patchbay_engine.Trigger_addon_refresh _
        | Patchbay_engine.Trigger_addon_act _
        | Patchbay_engine.Trigger_fusion_deliberate _ ->
            [])
      effects
  in
  let announced effects =
    List.concat_map
      (function
        | Patchbay_engine.Announce_stall { stalled; _ } -> cable_ids stalled
        | Patchbay_engine.Wake_keeper _
        | Patchbay_engine.Enqueued_group_inbox _
        | Patchbay_engine.Emit_derived_trigger _
        | Patchbay_engine.Quorum_understaffed _
        | Patchbay_engine.Trigger_addon_refresh _
        | Patchbay_engine.Trigger_addon_act _
        | Patchbay_engine.Trigger_fusion_deliberate _ ->
            [])
      effects
  in
  let st1, fx1 = step Patchbay_engine.empty_state (turn_closed ~n:1 ~keeper:"a") in
  Alcotest.check names "a's close wakes b once" [ "b" ] (woke fx1);
  Alcotest.check names "the wake names both cables" [ "closed-to-b"; "all-to-b" ]
    (woken_by fx1);
  let st2, fx2 = step (started world st1 "b") (turn_closed ~n:2 ~keeper:"a") in
  Alcotest.check names "both cables block, one notice" [ "keeper:b" ] (stalls fx2);
  Alcotest.check names "the notice names both cables" [ "closed-to-b"; "all-to-b" ]
    (announced fx2);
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
  let world = wake_world () in
  let step = stepper ~world patch in
  let st1, fx1 = step Patchbay_engine.empty_state (turn_closed ~n:0 ~keeper:"c") in
  Alcotest.check names "the first close wakes c" [ "c" ] (woke fx1);
  (* c records a Goal measurement each round, as the measurement tool counts
     it: the Goal is the ref, the observed value and evidence the content. *)
  let measured st ~value =
    match
      Patchbay_engine.record_progress st ~keeper_name:"c"
        ~kind:Patchbay_progress.Measurement ~ref_id:"goal-count"
        ~content_digest:
          (Patchbay_progress.digest_parts [ value; "artifact://count.log" ])
    with
    | Ok (st, _) -> st
    | Error detail -> Alcotest.failf "the measurement was not counted: %s" detail
  in
  let rec count st n =
    if n > 5 then st
    else
      let st_measured =
        measured (started world st "c") ~value:(string_of_int n)
      in
      let st', fx = step st_measured (turn_closed ~n ~keeper:"c") in
      Alcotest.check names (Printf.sprintf "round %d wakes c" n) [ "c" ] (woke fx);
      Alcotest.check names (Printf.sprintf "round %d does not stall" n) [] (stalls fx);
      count st' (n + 1)
  in
  let st6 = count st1 1 in
  let st7, fx7 =
    step (measured (started world st6 "c") ~value:"5") (turn_closed ~n:6 ~keeper:"c")
  in
  Alcotest.check names "the same measurement again is no progress: it stalls once"
    [ "keeper:c" ] (stalls fx7);
  Alcotest.check names "ops hears the stall" [ "ops" ] (woke fx7);
  let _, fx8 = step (started world st7 "c") (turn_closed ~n:7 ~keeper:"c") in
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
  let world = wake_world () in
  let step = stepper ~world patch in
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
  let st5, fx5 = step (started world st4 "k") (tool_succeeded ~n:4 ~keeper:"k") in
  Alcotest.check names "a turn before the tick leaves the wake waiting" []
    (woke fx5 @ stalls fx5);
  tick world "k";
  let _, fx6 = step (started world st5 "k") (tool_succeeded ~n:5 ~keeper:"k") in
  Alcotest.check names "after the tick's turn the new value wakes k" [ "k" ]
    (woke fx6)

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
  let world = wake_world () in
  let step = stepper ~world patch in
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
  let world = wake_world () in
  let step = stepper ~world patch in
  let st1, fx1 = step Patchbay_engine.empty_state (turn_closed ~n:1 ~keeper:"a") in
  Alcotest.check names "a's close wakes b" [ "b" ] (woke fx1);
  let st2, fx2 = step (started world st1 "b") (turn_closed ~n:2 ~keeper:"a") in
  Alcotest.check names "nothing new on either side stalls at keeper:b" [ "keeper:b" ]
    (stalls fx2);
  let st3 = counted (started world st2 "b") ~keeper:"a" ~task:"task-1" ~content:"rev-a" in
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
  let world = wake_world () in
  let step = stepper ~world patch in
  let st1, fx1 = step Patchbay_engine.empty_state (turn_closed ~n:1 ~keeper:"a") in
  Alcotest.check names "a's close wakes b" [ "b" ] (woke fx1);
  let st2, fx2 = step (started world st1 "b") (turn_closed ~n:2 ~keeper:"a") in
  Alcotest.check names "nothing new stalls at keeper:b" [ "keeper:b" ] (stalls fx2);
  let st3 = counted (started world st2 "b") ~keeper:"b" ~task:"task-1" ~content:"rev-b" in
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
        reading = Patchbay_engine.Every_member_read;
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
  let world = wake_world () in
  let step = stepper ~world ~rosters patch in
  let all_idle n =
    produced
      (Patchbay_producer.Group_all_idle
         { event_id = Printf.sprintf "idle-%d" n; group_id = builders })
  in
  let st1, fx1 = step Patchbay_engine.empty_state (all_idle 1) in
  Alcotest.check names "all_idle wakes lead" [ "lead" ] (woke fx1);
  let st2, fx2 = step (started world st1 "lead") (all_idle 2) in
  Alcotest.check names "an idle group with nothing new stalls at keeper:lead"
    [ "keeper:lead" ] (stalls fx2);
  let st3 = counted (started world st2 "lead") ~keeper:"m2" ~task:"task-1" ~content:"rev-a" in
  let _, fx3 = step st3 (all_idle 3) in
  Alcotest.check names "a member's progress wakes lead again" [ "lead" ] (woke fx3)

(* The judge woken by a panel's all_idle learns which Tasks the panel was
   woken for: the group keeps each Task once, at the latest revision, keeps
   no verdict or other pointer, and starts the next round empty. *)
let test_all_idle_carries_what_the_members_were_woken_for () =
  let panel = slug "panel" in
  let roster status : Patchbay_engine.group_roster list =
    [ { group_id = panel; members = [ ("p1", status); ("p2", status) ]; reading = Patchbay_engine.Every_member_read } ]
  in
  let patch =
    parse_patch ~id:"panel-judge"
      {|
[patch]
name = "Panel and judge"

[[cables]]
id = "submitted-to-panel"
from = "domain:tasks.out.task_submitted"
to = "group:panel.in.broadcast"
wake = "now"

[[cables]]
id = "approved-to-one"
from = "domain:verifier.out.verdict_approved"
to = "group:panel.in.dispatch_one"
wake = "now"

[[cables]]
id = "panel-to-judge"
from = "group:panel.out.all_idle"
to = "keeper:judge.in.inbox"
wake = "now"
|}
  in
  let world = wake_world () in
  let step status = stepper ~world ~rosters:(roster status) patch in
  let submitted ~event_id ~task =
    produced
      (Patchbay_producer.Task_moved
         {
           event_id;
           task_id = task;
           move = Patchbay_producer.Submitted;
           revision_digest = "content-" ^ event_id;
           actor = Some "author";
         })
  in
  let approved ~event_id ~task =
    produced
      (Patchbay_producer.Verdict_given
         {
           event_id;
           task_id = task;
           verification_id = "v-" ^ event_id;
           verdict = Patchbay_signal.Verdict_approved;
           producer = Some "author";
           actor = Some "verifier";
         })
  in
  let all_idle n =
    produced
      (Patchbay_producer.Group_all_idle
         { event_id = Printf.sprintf "idle-%d" n; group_id = panel })
  in
  let task_pointers effects =
    List.concat_map
      (function
        | Patchbay_engine.Wake_keeper { keeper_name = "judge"; envelope; _ } ->
            List.map
              (fun (r : Patchbay_first_class.payload_ref) ->
                Printf.sprintf "%s@%s"
                  (Patchbay_first_class.payload_ref_kind_to_string r.kind ^ ":" ^ r.id)
                  r.revision_digest)
              envelope.refs
        | Patchbay_engine.Wake_keeper _
        | Patchbay_engine.Enqueued_group_inbox _
        | Patchbay_engine.Announce_stall _
        | Patchbay_engine.Emit_derived_trigger _
        | Patchbay_engine.Quorum_understaffed _
        | Patchbay_engine.Trigger_addon_refresh _
        | Patchbay_engine.Trigger_addon_act _
        | Patchbay_engine.Trigger_fusion_deliberate _ ->
            [])
      effects
  in
  let idle = step Patchbay_engine.Member_idle in
  let busy = step Patchbay_engine.Member_busy in
  let st1, fx1 = idle Patchbay_engine.empty_state (submitted ~event_id:"ev-1" ~task:"task-1") in
  Alcotest.check names "task-1 wakes the panel" [ "p1"; "p2" ] (woke fx1);
  let st2, _ = idle st1 (submitted ~event_id:"ev-2" ~task:"task-2") in
  (* The members take their wakes, so task-1's next revision is delivered
     instead of joining the wake that still waits. *)
  let st2 = started world (started world st2 "p1") "p2" in
  let st3, fx3 = idle st2 (submitted ~event_id:"ev-3" ~task:"task-1") in
  Alcotest.check names "task-1's resubmission wakes the panel again" [ "p1"; "p2" ]
    (woke fx3);
  (* Both members are busy: the approval waits in the inbox until p1 takes
     it, and only then counts as a wake. *)
  let st4, fx4 = busy st3 (approved ~event_id:"ev-4" ~task:"task-3") in
  Alcotest.check names "a busy panel queues the approval" [] (woke fx4);
  let st5, drained = drain ~world ~group_id:panel ~keeper_name:"p1" st4 in
  Alcotest.check names "p1 takes the approval" [ "p1" ] (woke drained);
  (* What the group was woken for survives a restart. *)
  let st5 =
    let json = Patchbay_engine.state_to_yojson st5 in
    match Patchbay_engine.state_of_yojson json with
    | Ok restored ->
        Alcotest.(check string) "the woken refs read back"
          (Yojson.Safe.to_string json)
          (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson restored));
        restored
    | Error msg -> Alcotest.failf "a state with woken refs did not read back: %s" msg
  in
  let st6, fx6 = idle st5 (all_idle 1) in
  Alcotest.check names "all_idle wakes the judge" [ "judge" ] (woke fx6);
  Alcotest.check names
    "the judge reads each Task once, the latest revision last, and no verdict"
    [ "task:task-2@content-ev-2"; "task:task-1@content-ev-3"; "task:task-3@v-ev-4" ]
    (task_pointers fx6);
  let st7 = counted (started world st6 "judge") ~keeper:"p2" ~task:"task-2" ~content:"note" in
  let _, fx7 = idle st7 (all_idle 2) in
  Alcotest.check names "the next all_idle wakes the judge on progress" [ "judge" ] (woke fx7);
  Alcotest.check names "and carries nothing from the last round" [] (task_pointers fx7)

(* all_idle's value is the group's progress, not its refs. Envelopes routed
   into the group between two all_idle carry other Tasks, but no member
   moved: the second all_idle wakes nobody and stalls at the judge. *)
let test_all_idle_with_new_refs_and_no_progress_stalls () =
  let builders = slug "builders" in
  let rosters : Patchbay_engine.group_roster list =
    [
      {
        group_id = builders;
        members =
          [ ("m1", Patchbay_engine.Member_busy); ("m2", Patchbay_engine.Member_busy) ];
        reading = Patchbay_engine.Every_member_read;
      };
    ]
  in
  let patch =
    parse_patch ~id:"idle-refs"
      {|
[patch]
name = "Idle with refs"

[[cables]]
id = "submitted-to-builders"
from = "domain:tasks.out.task_submitted"
to = "group:builders.in.dispatch_one"
wake = "now"

[[cables]]
id = "idle-to-lead"
from = "group:builders.out.all_idle"
to = "keeper:lead.in.inbox"
wake = "now"
|}
  in
  let world = wake_world () in
  let step = stepper ~world ~rosters patch in
  let submitted ~event_id ~task =
    produced
      (Patchbay_producer.Task_moved
         {
           event_id;
           task_id = task;
           move = Patchbay_producer.Submitted;
           revision_digest = "content-" ^ event_id;
           actor = Some "author";
         })
  in
  let all_idle n =
    produced
      (Patchbay_producer.Group_all_idle
         { event_id = Printf.sprintf "idle-%d" n; group_id = builders })
  in
  let st1, _ = step Patchbay_engine.empty_state (submitted ~event_id:"ev-1" ~task:"task-1") in
  let st2, fx2 = step st1 (all_idle 1) in
  Alcotest.check names "the first all_idle wakes lead" [ "lead" ] (woke fx2);
  let st3, _ = step (started world st2 "lead") (submitted ~event_id:"ev-2" ~task:"task-2") in
  let _, fx4 = step st3 (all_idle 2) in
  Alcotest.check names "new refs alone wake nobody" [] (woke fx4);
  Alcotest.check names "the same group progress stalls at keeper:lead"
    [ "keeper:lead" ] (stalls fx4)

(* An item queued for an older revision of a Task, taken after a newer
   revision was routed into the group, does not put the older revision back:
   the group notes refs as envelopes are routed into it, not as items are
   taken. *)
let test_all_idle_carries_the_revision_routed_last () =
  let panel = slug "panel" in
  let roster status : Patchbay_engine.group_roster list =
    [ { group_id = panel; members = [ ("p1", status); ("p2", status) ]; reading = Patchbay_engine.Every_member_read } ]
  in
  let patch =
    parse_patch ~id:"panel-last"
      {|
[patch]
name = "Panel, latest revision"

[[cables]]
id = "submitted-to-one"
from = "domain:tasks.out.task_submitted"
to = "group:panel.in.dispatch_one"
wake = "now"

[[cables]]
id = "rejected-to-owner"
from = "domain:verifier.out.verdict_rejected"
to = "group:panel.in.route_owner"
wake = "now"

[[cables]]
id = "panel-to-judge"
from = "group:panel.out.all_idle"
to = "keeper:judge.in.inbox"
wake = "now"
|}
  in
  let world = wake_world () in
  let step status =
    stepper ~world ~rosters:(roster status)
      ~owner:(fun ~subject_key:_ -> Some "p1")
      patch
  in
  let busy = step Patchbay_engine.Member_busy in
  let idle = step Patchbay_engine.Member_idle in
  let st1, _ =
    busy Patchbay_engine.empty_state
      (produced
         (Patchbay_producer.Task_moved
            {
              event_id = "submit-1";
              task_id = "task-1";
              move = Patchbay_producer.Submitted;
              revision_digest = "content-submit-1";
              actor = Some "author";
            }))
  in
  let st2, fx2 =
    busy st1
      (produced
         (Patchbay_producer.Verdict_given
            {
              event_id = "verdict-1";
              task_id = "task-1";
              verification_id = "ver-1";
              verdict = Patchbay_signal.Verdict_rejected;
              producer = Some "author";
              actor = Some "verifier";
            }))
  in
  Alcotest.check names "the rejection goes to the owner" [ "p1" ] (woke fx2);
  let st3, by_p2 =
    drain ~world ~rosters:(roster Patchbay_engine.Member_busy) ~group_id:panel
      ~keeper_name:"p2" st2
  in
  Alcotest.check names "p2 takes the older submit" [ "p2" ]
    (woke by_p2);
  let _, fx4 =
    idle st3
      (produced
         (Patchbay_producer.Group_all_idle { event_id = "idle-1"; group_id = panel }))
  in
  Alcotest.(check (list string)) "the judge reads task-1 at the revision routed last"
    [ "task-1@ver-1" ]
    (List.concat_map
       (function
         | Patchbay_engine.Wake_keeper { keeper_name = "judge"; envelope; _ } ->
             List.map
               (fun (r : Patchbay_first_class.payload_ref) ->
                 r.id ^ "@" ^ r.revision_digest)
               envelope.refs
         | Patchbay_engine.Wake_keeper _
         | Patchbay_engine.Enqueued_group_inbox _
         | Patchbay_engine.Announce_stall _
         | Patchbay_engine.Emit_derived_trigger _
         | Patchbay_engine.Quorum_understaffed _
         | Patchbay_engine.Trigger_addon_refresh _
         | Patchbay_engine.Trigger_addon_act _
         | Patchbay_engine.Trigger_fusion_deliberate _ ->
             [])
       fx4)

let test_a_queued_wake_waits_on_the_member_who_takes_it () =
  let reviewers = slug "reviewers" in
  let roster status : Patchbay_engine.group_roster list =
    [ { group_id = reviewers; members = [ ("r1", status); ("r2", status) ]; reading = Patchbay_engine.Every_member_read } ]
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
  let world = wake_world () in
  let busy = stepper ~world ~rosters:(roster Patchbay_engine.Member_busy) patch in
  let st1, fx1 = busy Patchbay_engine.empty_state (tool_succeeded ~n:1 ~keeper:"k") in
  Alcotest.check names "everyone busy: nobody woken yet" [] (woke fx1);
  Alcotest.(check int) "one item queued" 1
    (List.length (Patchbay_engine.group_inbox st1 ~group_id:reviewers));
  let st2 = counted st1 ~keeper:"k" ~task:"task-1" ~content:"rev-a" in
  let st3, fx3 = busy (started world st2 "r1") (tool_succeeded ~n:2 ~keeper:"k") in
  Alcotest.check names "the queued item still waits" [] (woke fx3);
  Alcotest.(check int) "nothing more is queued" 1
    (List.length (Patchbay_engine.group_inbox st3 ~group_id:reviewers));
  let st4, drained = drain ~world ~group_id:reviewers ~keeper_name:"r2" st3 in
  Alcotest.check names "r2 takes the item" [ "r2" ]
    (woke drained);
  let st5, fx5 = busy (started world st4 "r1") (tool_succeeded ~n:3 ~keeper:"k") in
  Alcotest.check names "r1's turn does not release r2's wake" [] (woke fx5);
  Alcotest.(check int) "and queues nothing for it" 0
    (List.length (Patchbay_engine.group_inbox st5 ~group_id:reviewers));
  let idle = stepper ~world ~rosters:(roster Patchbay_engine.Member_idle) patch in
  let _, fx6 = idle (started world st5 "r2") (tool_succeeded ~n:4 ~keeper:"k") in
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

let busy_reviewers ~world =
  let reviewers = slug "reviewers" in
  let rosters : Patchbay_engine.group_roster list =
    [
      {
        group_id = reviewers;
        members =
          [ ("r1", Patchbay_engine.Member_busy); ("r2", Patchbay_engine.Member_busy) ];
        reading = Patchbay_engine.Every_member_read;
      };
    ]
  in
  (reviewers, rosters, stepper ~world ~rosters reviewers_tool_patch)

let twice_to_reviewers =
  parse_patch ~id:"twice"
    {|
[patch]
name = "Twice"

[[cables]]
id = "tick-to-reviewers"
from = "tool:masc_tasks.out.succeeded"
to = "group:reviewers.in.dispatch_one"
wake = "at_tick"

[[cables]]
id = "now-to-reviewers"
from = "tool:masc_tasks.out.succeeded"
to = "group:reviewers.in.dispatch_one"
wake = "now"
|}

let cable_ids sources =
  let first, rest = sources in
  List.map (fun (src : Patchbay_engine.cable_source) -> src.cable_id) (first :: rest)

(* Two cables carry one envelope into one busy group. The group queues one
   item that names both cables and takes the more urgent wake, so no member
   is woken twice with the envelope. The member that drains it is woken once,
   and both cables then wait on that member's turn. *)
let test_one_item_carries_every_cable_that_queued_its_envelope () =
  let world = wake_world () in
  let reviewers, rosters, _ = busy_reviewers ~world in
  let busy = stepper ~world ~rosters twice_to_reviewers in
  let inbox st = List.length (Patchbay_engine.group_inbox st ~group_id:reviewers) in
  let st1, fx1 = busy Patchbay_engine.empty_state (tool_succeeded ~n:1 ~keeper:"k") in
  (match fx1 with
  | [ Patchbay_engine.Enqueued_group_inbox item ] ->
      Alcotest.check names "the item names both cables"
        [ "tick-to-reviewers"; "now-to-reviewers" ] (cable_ids item.sources);
      Alcotest.(check string) "and takes the more urgent wake" "now"
        (Patchbay_first_class.wake_mode_to_string item.wake)
  | _ -> Alcotest.failf "expected one queued item, got %d effects" (List.length fx1));
  let st2, drained = drain ~world ~group_id:reviewers ~keeper_name:"r1" st1 in
  (match drained with
  | [ Patchbay_engine.Wake_keeper { keeper_name = "r1"; sources; _ } ] ->
      Alcotest.check names "r1 is woken once, for both cables"
        [ "tick-to-reviewers"; "now-to-reviewers" ] (cable_ids sources)
  | [] | _ :: _ -> Alcotest.fail "r1 drains nothing");
  Alcotest.(check int) "the inbox is empty" 0 (inbox st2);
  let st3 = counted st2 ~keeper:"k" ~task:"task-1" ~content:"rev-a" in
  let st4, fx4 = busy st3 (tool_succeeded ~n:2 ~keeper:"k") in
  Alcotest.check names "both cables wait on r1's turn" [] (woke fx4 @ stalls fx4);
  Alcotest.(check int) "so nothing is queued" 0 (inbox st4);
  let st5, _ = busy (started world st4 "r1") (tool_succeeded ~n:3 ~keeper:"k") in
  Alcotest.(check int) "after r1's turn the new value queues one item" 1 (inbox st5)

(* Two cables into [target], the same envelope on each: [first] then
   [second], with their wake modes and whether each leaves the sender out. *)
let two_cables_into ~target ~first ~second =
  let cable id (wake, exclude) =
    Printf.sprintf
      "[[cables]]\nid = \"%s\"\nfrom = \"tool:masc_tasks.out.succeeded\"\n\
       to = \"%s\"\nwake = \"%s\"\nexclude_actor = %b\n"
      id target
      (Patchbay_first_class.wake_mode_to_string wake)
      exclude
  in
  parse_patch ~id:"two-cables"
    ("[patch]\nname = \"Two cables\"\n\n" ^ cable "first" first ^ "\n"
   ^ cable "second" second)

(* One item for an envelope, and one wake for a Keeper and an envelope, take
   the most urgent wake mode of the cables that made them, in either order:
   now, then at_tick, then carry. *)
let test_an_item_takes_the_wake_mode_a_merged_wake_takes () =
  let now = Patchbay_first_class.Wake_now
  and tick = Patchbay_first_class.Wake_at_tick
  and carry = Patchbay_first_class.Wake_carry in
  let mode = Patchbay_first_class.wake_mode_to_string in
  List.iter
    (fun (first, second, merged) ->
      let label = Printf.sprintf "%s then %s" (mode first) (mode second) in
      let world = wake_world () in
      let reviewers, rosters, _ = busy_reviewers ~world in
      let into_group =
        stepper ~world ~rosters
          (two_cables_into ~target:"group:reviewers.in.dispatch_one"
             ~first:(first, false) ~second:(second, false))
      in
      let st, fx = into_group Patchbay_engine.empty_state (tool_succeeded ~n:1 ~keeper:"k") in
      (match fx with
      | [ Patchbay_engine.Enqueued_group_inbox item ] ->
          Alcotest.(check string) (label ^ ": the item's wake") (mode merged)
            (mode item.wake);
          Alcotest.check names (label ^ ": the item names both cables")
            [ "first"; "second" ] (cable_ids item.sources)
      | _ ->
          Alcotest.failf "%s: expected one queued item, got %d effects" label
            (List.length fx));
      Alcotest.(check int) (label ^ ": one item") 1
        (List.length (Patchbay_engine.group_inbox st ~group_id:reviewers));
      let into_keeper =
        stepper ~world
          (two_cables_into ~target:"keeper:k2.in.inbox" ~first:(first, false)
             ~second:(second, false))
      in
      match
        into_keeper Patchbay_engine.empty_state (tool_succeeded ~n:2 ~keeper:"k")
      with
      | _, [ Patchbay_engine.Wake_keeper { wake; sources; _ } ] ->
          Alcotest.(check string) (label ^ ": the merged wake's mode")
            (mode merged) (mode wake);
          Alcotest.check names (label ^ ": the wake names both cables")
            [ "first"; "second" ] (cable_ids sources)
      | _, fx ->
          Alcotest.failf "%s: expected one wake, got %d effects" label
            (List.length fx))
    [
      (now, now, now);
      (now, tick, now);
      (now, carry, now);
      (tick, now, now);
      (tick, tick, tick);
      (tick, carry, tick);
      (carry, now, now);
      (carry, tick, tick);
      (carry, carry, carry);
    ]

(* An item leaves the sender out when any cable that queued it does: one
   member takes it, so it keeps every cable's rule. The sender, a member
   itself, leaves the item to the others. *)
let test_an_item_leaves_the_sender_out_when_any_cable_does () =
  let reviewers = slug "reviewers" in
  let rosters : Patchbay_engine.group_roster list =
    [
      {
        group_id = reviewers;
        members =
          [ ("k", Patchbay_engine.Member_busy); ("r", Patchbay_engine.Member_busy) ];
        reading = Patchbay_engine.Every_member_read;
      };
    ]
  in
  List.iter
    (fun (first, second, left_out) ->
      let label = Printf.sprintf "exclude %b then %b" first second in
      let world = wake_world () in
      let busy =
        stepper ~world ~rosters
          (two_cables_into ~target:"group:reviewers.in.dispatch_one"
             ~first:(Patchbay_first_class.Wake_now, first)
             ~second:(Patchbay_first_class.Wake_now, second))
      in
      let st, fx = busy Patchbay_engine.empty_state (tool_succeeded ~n:1 ~keeper:"k") in
      (match fx with
      | [ Patchbay_engine.Enqueued_group_inbox item ] ->
          Alcotest.(check (option string)) (label ^ ": the item leaves out")
            left_out item.exclude_actor
      | _ ->
          Alcotest.failf "%s: expected one queued item, got %d effects" label
            (List.length fx));
      let st, by_sender = drain ~world ~group_id:reviewers ~keeper_name:"k" st in
      match left_out with
      | Some _ ->
          Alcotest.check names (label ^ ": the sender leaves it") []
            (woke by_sender);
          let _, by_other = drain ~world ~group_id:reviewers ~keeper_name:"r" st in
          Alcotest.check names (label ^ ": another member takes it") [ "r" ]
            (woke by_other)
      | None ->
          Alcotest.check names (label ^ ": the sender may take it") [ "k" ]
            (woke by_sender))
    [
      (true, false, Some "k");
      (false, true, Some "k");
      (true, true, Some "k");
      (false, false, None);
    ]

(* A member that already holds an envelope takes its item into the wake it
   holds it through: a second wake for the same envelope would be refused as
   the same wake, and leaving the item to another member would wake two
   members for one dispatch_one. The cable that queued the item then waits
   on that wake. *)
let test_a_member_that_holds_the_envelope_takes_the_item_in () =
  let world = wake_world () in
  let reviewers, _, busy = busy_reviewers ~world in
  let st1, _ = busy Patchbay_engine.empty_state (tool_succeeded ~n:1 ~keeper:"k") in
  world_sent world
    [
      Patchbay_engine.Wake_keeper
        {
          keeper_name = "r1";
          wake = Patchbay_first_class.Wake_now;
          envelope = tool_succeeded ~n:1 ~keeper:"k";
          wake_id = "tool-1";
          sources =
            ( {
                patch_id = "elsewhere";
                cable_id = "direct";
                from_jack =
                  (match
                     Patchbay_first_class.parse_out_jack
                       "tool:masc_tasks.out.succeeded"
                   with
                  | Ok jack -> jack
                  | Error msg -> Alcotest.fail msg);
              },
              [] );
        };
    ];
  let st2, by_r1 = drain ~world ~group_id:reviewers ~keeper_name:"r1" st1 in
  Alcotest.check names "r1, already woken with it, gets no second wake" []
    (woke by_r1);
  Alcotest.(check int) "and the item left the inbox" 0
    (List.length (Patchbay_engine.group_inbox st2 ~group_id:reviewers));
  Alcotest.(check (list string)) "the cable waits on r1's wake"
    [ {|{"kind":"turn","wakes":[{"keeper":"r1","wake_id":"tool-1"}]}|} ]
    (List.map
       (fun row -> Yojson.Safe.to_string (Yojson.Safe.Util.member "awaiting" row))
       Yojson.Safe.Util.(
         Patchbay_engine.state_to_yojson st2 |> member "sent_wakes" |> to_list));
  let _, by_r2 = drain ~world ~group_id:reviewers ~keeper_name:"r2" st2 in
  Alcotest.check names "r2 has nothing left to take" []
    (woke by_r2)

let mentions ~fragment msg =
  let n = String.length fragment and m = String.length msg in
  let rec at i = i + n <= m && (String.equal (String.sub msg i n) fragment || at (i + 1)) in
  at 0

let test_the_decoder_refuses_waits_nothing_can_end () =
  let _, _, busy = busy_reviewers ~world:(wake_world ()) in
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
  refused "the same envelope queued twice in one group"
    ~fragment:"two items for the envelope"
    (with_field "group_inboxes" queued_twice);
  (* A wake sent to Keepers names each of them with the wake id it went out
     under: one that names nobody can never end, and one Keeper holds an
     envelope through one wake. *)
  let st_turn, _ =
    stepper ~world:(wake_world ()) tool_loop_patch Patchbay_engine.empty_state
      (tool_succeeded ~n:1 ~keeper:"k")
  in
  let with_awaiting awaiting =
    match Patchbay_engine.state_to_yojson st_turn with
    | `Assoc fields ->
        `Assoc
          (List.map
             (fun (name, value) ->
               match (name, value) with
               | "sent_wakes", `List [ `Assoc row ] ->
                   ( name,
                     `List
                       [
                         `Assoc
                           (List.map
                              (fun (field, v) ->
                                if String.equal field "awaiting" then (field, awaiting)
                                else (field, v))
                              row);
                       ] )
               | "sent_wakes", _ -> Alcotest.fail "expected one sent wake"
               | _ -> (name, value))
             fields)
    | _ -> Alcotest.fail "the state is not an object"
  in
  let wake keeper wake_id =
    `Assoc [ ("keeper", `String keeper); ("wake_id", `String wake_id) ]
  in
  let turn wakes = `Assoc [ ("kind", `String "turn"); ("wakes", `List wakes) ] in
  (match Patchbay_engine.state_of_yojson (with_awaiting (turn [ wake "k" "tool-1" ])) with
  | Ok _ -> ()
  | Error msg -> Alcotest.failf "the state as written was refused: %s" msg);
  refused "a wake to nobody" ~fragment:"went to nobody" (with_awaiting (turn []));
  refused "one Keeper woken twice by one wake" ~fragment:"duplicate keeper"
    (with_awaiting (turn [ wake "k" "tool-1"; wake "k" "tool-2" ]));
  refused "a wake that names an envelope, not its wake ids"
    ~fragment:"unknown field"
    (with_awaiting
       (`Assoc
          [
            ("kind", `String "turn");
            ("event_id", `String "tool-1");
            ("keepers", `List [ `String "k" ]);
          ]))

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
  let world = wake_world () in
  let step = stepper ~world tool_loop_patch in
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
          Alcotest.test_case "engine ids are read from the envelopes they name"
            `Quick test_engine_ids_are_read_from_the_envelopes_they_name;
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
          Alcotest.test_case "one item carries every cable that queued it"
            `Quick test_one_item_carries_every_cable_that_queued_its_envelope;
          Alcotest.test_case "an item takes the wake mode a merged wake takes"
            `Quick test_an_item_takes_the_wake_mode_a_merged_wake_takes;
          Alcotest.test_case "an item leaves the sender out when any cable does"
            `Quick test_an_item_leaves_the_sender_out_when_any_cable_does;
          Alcotest.test_case "a member holding the envelope takes the item in"
            `Quick test_a_member_that_holds_the_envelope_takes_the_item_in;
          Alcotest.test_case "the decoder refuses waits nothing can end"
            `Quick test_the_decoder_refuses_waits_nothing_can_end;
          Alcotest.test_case "all_idle compares the group progress" `Quick
            test_all_idle_compares_the_group_progress;
          Alcotest.test_case "all_idle carries what the members were woken for"
            `Quick test_all_idle_carries_what_the_members_were_woken_for;
          Alcotest.test_case "all_idle with new refs and no progress stalls"
            `Quick test_all_idle_with_new_refs_and_no_progress_stalls;
          Alcotest.test_case "all_idle carries the revision routed last" `Quick
            test_all_idle_carries_the_revision_routed_last;
          Alcotest.test_case "a queued wake waits on the member who takes it"
            `Quick test_a_queued_wake_waits_on_the_member_who_takes_it;
          Alcotest.test_case "state v3 round trip, v2 refused" `Quick
            test_state_v3_round_trip_and_v2_refusal;
          Alcotest.test_case "a kept row names a kind that keeps content"
            `Quick test_a_kept_row_names_a_kind_that_keeps_content;
        ] );
    ]

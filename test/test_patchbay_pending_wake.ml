(* When a cable's sent wake waits and when it stops waiting
   (RFC-patchbay-stages-first-class-modules-across-bays §7.14, "엔진이 지킬
   것"; RFC-a-patch-cable-connects-named-jacks-across-modules §6.2-2). The
   sent wake has the Sample & Hold key (patch, cable, subject, sender). It
   waits until a turn of a Keeper it woke takes it, or until it is lost on
   its way. A restart keeps it. *)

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
  |> List.sort String.compare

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

let queued effects =
  List.filter_map
    (function
      | Patchbay_engine.Enqueued_group_inbox item ->
          Some (Patchbay_first_class.slug_to_string item.group_id)
      | Patchbay_engine.Wake_keeper _
      | Patchbay_engine.Announce_stall _
      | Patchbay_engine.Emit_derived_trigger _
      | Patchbay_engine.Quorum_understaffed _
      | Patchbay_engine.Trigger_addon_refresh _
      | Patchbay_engine.Trigger_addon_act _
      | Patchbay_engine.Trigger_fusion_deliberate _ ->
          None)
    effects

let idle_roster group members : Patchbay_engine.group_roster =
  {
    group_id = group;
    members = List.map (fun m -> (m, Patchbay_engine.Member_idle)) members;
    reading = Patchbay_engine.Every_member_read;
  }

let busy_roster group members : Patchbay_engine.group_roster =
  {
    group_id = group;
    members = List.map (fun m -> (m, Patchbay_engine.Member_busy)) members;
    reading = Patchbay_engine.Every_member_read;
  }

let tool_succeeded ~n =
  produced
    (Patchbay_producer.Tool_settled
       {
         event_id = Printf.sprintf "tool-%d" n;
         tool_name = "masc_tasks";
         outcome = Patchbay_producer.Succeeded;
         actor = Some "k";
       })

let turn_closed ~n ~keeper =
  produced
    (Patchbay_producer.Keeper_turn_closed
       { event_id = Printf.sprintf "closed-%d" n; keeper_name = keeper })

(* Submit number [n] of [task], with content of its own, so each submit is a
   new value and only submit [n] made again repeats one. [sent] counts the
   times that content is submitted, each under an event id of its own: the
   same event id again would be a replay, held back quietly. *)
let task_submitted ?(sent = 1) ~n ~task () =
  produced
    (Patchbay_producer.Task_moved
       {
         event_id =
           (if sent = 1 then Printf.sprintf "submit-%d" n
            else Printf.sprintf "submit-%d-sent-%d" n sent);
         task_id = task;
         move = Patchbay_producer.Submitted;
         revision_digest = Printf.sprintf "content-%d" n;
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

(* Every wake of [keeper] still on its way is lost: its schedule failed, or
   it had none yet when the server stopped. *)
let lost w keeper =
  move ~src:w.scheduled ~dst:(Some w.ended) keeper;
  move ~src:w.queued ~dst:(Some w.ended) keeper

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
let sent_keys st = List.map row_key (state_rows "sent_wakes" st)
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
   task-1 woke, and its owner y would never wake. Each subject waits on its
   own wake, and a submit made again after its wake was taken stalls. *)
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
  let world = wake_world () in
  let step =
    stepper ~world ~rosters:[ idle_roster builders [ "x"; "y" ] ] ~owner patch
  in
  let st1, fx1 =
    step Patchbay_engine.empty_state (task_submitted ~n:1 ~task:"task-1" ())
  in
  Alcotest.check names "task-1 wakes its owner x" [ "x" ] (woke fx1);
  let st2, fx2 = step st1 (task_submitted ~n:2 ~task:"task-2" ()) in
  Alcotest.check names "task-2 wakes y while x's wake is pending" [ "y" ]
    (woke fx2);
  Alcotest.check names "two subjects, two sent wakes"
    [ "owners/submit-to-owner/task-1"; "owners/submit-to-owner/task-2" ]
    (sent_keys st2);
  let st3, fx3 =
    step (started world st2 "x") (task_submitted ~sent:2 ~n:1 ~task:"task-1" ())
  in
  Alcotest.check names "submit-1 made again after x's turn stalls at group:builders"
    [ "group:builders" ] (stalls fx3);
  Alcotest.check names "only the stall listener wakes" [ "ops" ] (woke fx3);
  let st4, fx4 = step st3 (task_submitted ~sent:2 ~n:2 ~task:"task-2" ()) in
  Alcotest.check names "submit-2 made again still waits on y's turn" []
    (woke fx4 @ stalls fx4);
  let st5, fx5 = step st4 (task_submitted ~sent:3 ~n:1 ~task:"task-1" ()) in
  Alcotest.check names "the stall of task-1 is announced once" []
    (woke fx5 @ stalls fx5);
  let _, fx6 = step st5 (task_submitted ~n:6 ~task:"task-1" ()) in
  Alcotest.check names "a new submit of task-1 wakes x again" [ "x" ] (woke fx6)

(* §7.14: broadcast and quorum wake several Keepers; the first turn among
   them takes the cable's wake. *)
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
  let world = wake_world () in
  let step =
    stepper ~world ~rosters:[ idle_roster reviewers [ "r1"; "r2" ] ] patch
  in
  let st1, fx1 = step Patchbay_engine.empty_state (turn_closed ~n:1 ~keeper:"a") in
  Alcotest.check names "a's close wakes both reviewers" [ "r1"; "r2" ] (woke fx1);
  let st2 = counted st1 ~keeper:"a" ~task:"task-1" ~content:"rev-a" in
  let st3, fx3 = step st2 (turn_closed ~n:2 ~keeper:"a") in
  Alcotest.check names "a new value waits while no reviewer has started" []
    (woke fx3 @ stalls fx3);
  let _, fx4 = step (started world st3 "r2") (turn_closed ~n:3 ~keeper:"a") in
  Alcotest.check names "r2's turn alone releases the cable" [ "r1"; "r2" ]
    (woke fx4)

(* §7.14 "판정 뒤 hold_update_of 대로 저장 칸을 바꾸고 pending_after 를
   저장한다 ... 한 쓰기로": the state one step returns holds both the held
   value and the sent wake. The row stays until the next decision on its
   key; whether the wake still waits is read from the world each time. *)
let test_the_hold_and_the_sent_wake_are_one_write () =
  let world = wake_world () in
  let step = stepper ~world (tool_loop_patch ~wake:"now") in
  let st1, _ = step Patchbay_engine.empty_state (tool_succeeded ~n:1) in
  Alcotest.check names "the delivery stores the hold"
    [ "tool-loop/tool-to-k/masc_tasks" ] (held_keys st1);
  Alcotest.check names "and the sent wake, under the same key"
    [ "tool-loop/tool-to-k/masc_tasks" ] (sent_keys st1);
  Alcotest.(check string) "the sent wake names its Keeper and wake id"
    {|{"kind":"turn","wakes":[{"keeper":"k","wake_id":"tool-1"}]}|}
    (Yojson.Safe.to_string
       (Yojson.Safe.Util.member "awaiting"
          (List.hd (state_rows "sent_wakes" st1))));
  let restored =
    match
      Patchbay_engine.state_of_yojson (Patchbay_engine.state_to_yojson st1)
    with
    | Ok st -> st
    | Error msg -> Alcotest.failf "state did not read back: %s" msg
  in
  let st2, fx2 = step restored (tool_succeeded ~n:2) in
  Alcotest.check names "the written wake still holds the cable" []
    (woke fx2 @ stalls fx2);
  let st3, fx3 = step (started world st2 "k") (tool_succeeded ~n:3) in
  Alcotest.check names "once k's turn takes it, the same value stalls"
    [ "keeper:k" ] (stalls fx3);
  Alcotest.check names "that decision drops the sent wake" [] (sent_keys st3);
  Alcotest.check names "and keeps the hold" (held_keys st1) (held_keys st3)

(* §7.14: a turn takes only the wakes its Keeper's queue holds. A chat turn
   of k before the tick takes nothing, so the same value keeps waiting and
   no stall is announced early. The tick's turn takes the wake, and only then
   does the same value stall, once. *)
let test_a_turn_before_the_tick_does_not_take_the_wake () =
  let world = wake_world () in
  let step = stepper ~world (tool_loop_patch ~wake:"at_tick") in
  let st1, fx1 = step Patchbay_engine.empty_state (tool_succeeded ~n:1) in
  Alcotest.check names "the first call wakes k at the tick" [ "k" ] (woke fx1);
  let st2, fx2 = step (started world st1 "k") (tool_succeeded ~n:2) in
  Alcotest.check names "after a chat turn the same value still waits" []
    (woke fx2 @ stalls fx2);
  tick world "k";
  let st3, fx3 = step (started world st2 "k") (tool_succeeded ~n:3) in
  Alcotest.check names "after the tick's turn it stalls at keeper:k"
    [ "keeper:k" ] (stalls fx3);
  Alcotest.check names "only the stall listener wakes" [ "ops" ] (woke fx3);
  let _, fx4 = step st3 (tool_succeeded ~n:4) in
  Alcotest.check names "no second wake and no second stall" []
    (woke fx4 @ stalls fx4);
  Alcotest.(check int) "k was woken once, by the original at_tick wake" 1
    (List.length
       (List.filter (String.equal "k") (woke (fx1 @ fx2 @ fx3 @ fx4))))

(* Cable RFC §6.2-4 routes Patch_stalled past Sample & Hold. A listener still
   wakes once per held value, because the stall itself is announced once per
   value (§7.14 proof 7, empty_loop_announces_stall_at_most_once). *)
let test_a_stall_listener_wakes_once_per_held_value () =
  let world = wake_world () in
  let step = stepper ~world (tool_loop_patch ~wake:"now") in
  let rec rounds st n ~until acc =
    if n > until then (st, acc)
    else
      let st = started world (started world st "k") "ops" in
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

(* §7.14: a restart keeps the sent wakes and the holds. What a wake's
   schedule and its Keeper's queue say decides: a wake still on its way
   holds the cable, and a wake lost on its way holds nothing. *)
let test_a_restart_keeps_what_still_waits () =
  let world = wake_world () in
  let step = stepper ~world (tool_loop_patch ~wake:"at_tick") in
  let st1, _ = step Patchbay_engine.empty_state (tool_succeeded ~n:1) in
  let restarted =
    match
      Patchbay_engine.state_of_yojson (Patchbay_engine.state_to_yojson st1)
    with
    | Ok st -> st
    | Error msg -> Alcotest.failf "state did not read back: %s" msg
  in
  Alcotest.check names "the sent wake survives the restart" (sent_keys st1)
    (sent_keys restarted);
  Alcotest.check names "and so do the holds" (held_keys st1)
    (held_keys restarted);
  let st2, fx2 = step restarted (tool_succeeded ~n:2) in
  Alcotest.check names "a wake still on its way holds the cable" []
    (woke fx2 @ stalls fx2);
  lost world "k";
  let st3, fx3 = step st2 (tool_succeeded ~n:3) in
  Alcotest.check names "a lost wake holds nothing: the same value stalls"
    [ "keeper:k" ] (stalls fx3);
  let st4 = counted st3 ~keeper:"k" ~task:"task-1" ~content:"rev-a" in
  let _, fx4 = step st4 (tool_succeeded ~n:4) in
  Alcotest.check names "a new value wakes k" [ "k" ] (woke fx4)

let woke_with effects =
  List.filter_map
    (function
      | Patchbay_engine.Wake_keeper { keeper_name; envelope; _ } ->
          Some (keeper_name ^ "<" ^ envelope.event_id ^ ">")
      | Patchbay_engine.Enqueued_group_inbox _
      | Patchbay_engine.Announce_stall _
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
  let world = wake_world () in
  let busy = stepper ~world ~rosters:[ busy_roster g [ "a"; "b" ] ] patch in
  let idle = stepper ~world ~rosters:[ idle_roster g [ "a"; "b" ] ] patch in
  let st1, fx1 =
    busy Patchbay_engine.empty_state (task_submitted ~n:1 ~task:"task-1" ())
  in
  Alcotest.check names "everyone busy: the submit waits" [] (woke fx1);
  let st2, fx2 = idle st1 (task_submitted ~n:2 ~task:"task-1" ()) in
  Alcotest.check names "a takes the waiting submit; submit-2 waits on a's turn"
    [ "a<submit-1>" ] (woke_with fx2);
  Alcotest.(check int) "the inbox is empty" 0
    (List.length (Patchbay_engine.group_inbox st2 ~group_id:g));
  let _, fx3 =
    idle (started world st2 "a") (task_submitted ~n:3 ~task:"task-1" ())
  in
  Alcotest.(check int) "after a's turn starts a new submit wakes a member" 1
    (List.length (woke fx3))

(* When no member can take the envelope, the cable delivers nothing, as a
   broadcast with no eligible member does: no item waits for a member that
   does not exist, and no pending wake holds the cable. *)
let test_a_group_nobody_can_take_from_holds_nothing () =
  let g = slug "g" in
  let submit n = task_submitted ~n ~task:"task-1" () in
  let check label ~exclude_actor rosters =
    let step = stepper ~world:(wake_world ()) ~rosters (review_patch ~exclude_actor) in
    let st1, fx1 = step Patchbay_engine.empty_state (submit 1) in
    Alcotest.check names (label ^ ": nobody is woken") [] (woke fx1);
    Alcotest.check names (label ^ ": nothing is queued") [] (queued fx1);
    Alcotest.check names (label ^ ": nothing waits") [] (sent_keys st1);
    Alcotest.check names (label ^ ": nothing is held") [] (held_keys st1);
    Alcotest.(check int) (label ^ ": the inbox stays empty") 0
      (List.length (Patchbay_engine.group_inbox st1 ~group_id:g))
  in
  check "an empty group" ~exclude_actor:false [ idle_roster g [] ];
  check "a deleted group" ~exclude_actor:false [];
  check "only the excluded actor" ~exclude_actor:true [ idle_roster g [ "author" ] ]

(* --- What the server holds decides where a wake stands (§7.14) --- *)

let fate_name = function
  | Patchbay_wake_guard.Wake_waits -> "waits"
  | Patchbay_wake_guard.Wake_taken -> "taken"
  | Patchbay_wake_guard.Wake_never_sent -> "never sent"
  | Patchbay_wake_guard.Wake_ended_without_turn -> "ended"

let queue_never_read () = Alcotest.fail "the queue was read"

(* The sequence a wake goes through on the server, read after each step. *)
let test_a_wake_is_taken_only_by_a_turn_that_reads_it () =
  let read ?(on_its_way = false) ?(in_running_turn = false)
      ?(queue = queue_never_read) schedule =
    fate_name
      (Patchbay_wake_fate.fate ~schedule ~on_its_way ~in_running_turn ~queue)
  in
  let holds () = Patchbay_wake_fate.Queue_holds_it in
  let lacks () = Patchbay_wake_fate.Queue_lacks_it in
  Alcotest.(check (list string)) "sent, scheduled, queued, taken"
    [ "waits"; "waits"; "waits"; "waits"; "taken"; "waits"; "taken" ]
    [
      read ~on_its_way:true Patchbay_wake_fate.Not_scheduled;
      read Patchbay_wake_fate.Not_yet_queued;
      read ~in_running_turn:false Patchbay_wake_fate.Not_yet_queued;
      (* A chat turn runs while the wake sits in the queue. *)
      read ~queue:holds Patchbay_wake_fate.Queued;
      (* The next turn's batch holds it. *)
      read ~in_running_turn:true Patchbay_wake_fate.Queued;
      (* That turn failed: its batch stays in the queue. *)
      read ~queue:holds Patchbay_wake_fate.Queued;
      (* A later turn succeeded and the queue let the batch go. *)
      read ~queue:lacks Patchbay_wake_fate.Queued;
    ];
  Alcotest.(check string) "a schedule that failed, was cancelled or expired"
    "ended" (read Patchbay_wake_fate.Never_queued);
  Alcotest.(check string) "no schedule and none on its way" "never sent"
    (read Patchbay_wake_fate.Not_scheduled);
  Alcotest.(check (list string)) "a read that failed holds the cable"
    [ "waits"; "waits" ]
    [
      read Patchbay_wake_fate.Ledger_unreadable;
      read
        ~queue:(fun () -> Patchbay_wake_fate.Queue_unreadable)
        Patchbay_wake_fate.Queued;
    ];
  Alcotest.(check string) "one schedule per Keeper and wake id"
    (Patchbay_wake_fate.schedule_id ~keeper_name:"k" ~wake_id:"e-1")
    (Patchbay_wake_fate.schedule_id ~keeper_name:"k" ~wake_id:"e-1");
  Alcotest.(check bool) "another wake id has another schedule" false
    (String.equal
       (Patchbay_wake_fate.schedule_id ~keeper_name:"k" ~wake_id:"e-1")
       (Patchbay_wake_fate.schedule_id ~keeper_name:"k" ~wake_id:"e-2"));
  Alcotest.(check bool) "so does another Keeper" false
    (String.equal
       (Patchbay_wake_fate.schedule_id ~keeper_name:"k" ~wake_id:"e-1")
       (Patchbay_wake_fate.schedule_id ~keeper_name:"j" ~wake_id:"e-1"))

(* The tool loop of §6.2 against a server: the same value waits while k's
   wake is scheduled and while a chat turn runs, and stalls once the turn
   that read the wake is running. *)
let test_a_chat_turn_does_not_end_the_wait () =
  let schedules = Hashtbl.create 4 in
  let queue = ref [] and batch = ref [] in
  let fates : Patchbay_wake_guard.wake_fates =
   fun ~keeper_name ~wake_id ->
    let wake = (keeper_name, wake_id) in
    Patchbay_wake_fate.fate
      ~schedule:
        (Option.value
           (Hashtbl.find_opt schedules wake)
           ~default:Patchbay_wake_fate.Not_scheduled)
      ~on_its_way:false
      ~in_running_turn:(List.mem wake !batch)
      ~queue:(fun () ->
        if List.mem wake !queue then Patchbay_wake_fate.Queue_holds_it
        else Patchbay_wake_fate.Queue_lacks_it)
  in
  let step st env =
    let st', fx =
      Patchbay_engine.step_trigger ~wakes:fates
        ~patches:[ tool_loop_patch ~wake:"now" ]
        ~eval_gate:(fun _ -> true) ~rosters:[]
        ~owner_of_subject:(fun ~subject_key:_ -> None) st env
    in
    List.iter
      (function
        | Patchbay_engine.Wake_keeper { keeper_name; wake_id; _ } ->
            Hashtbl.replace schedules (keeper_name, wake_id)
              Patchbay_wake_fate.Not_yet_queued
        | Patchbay_engine.Enqueued_group_inbox _
        | Patchbay_engine.Announce_stall _
        | Patchbay_engine.Emit_derived_trigger _
        | Patchbay_engine.Quorum_understaffed _
        | Patchbay_engine.Trigger_addon_refresh _
        | Patchbay_engine.Trigger_addon_act _
        | Patchbay_engine.Trigger_fusion_deliberate _ ->
            ())
      fx;
    (st', fx)
  in
  let st1, fx1 = step Patchbay_engine.empty_state (tool_succeeded ~n:1) in
  Alcotest.check names "the first call wakes k" [ "k" ] (woke fx1);
  let st2, fx2 = step st1 (tool_succeeded ~n:2) in
  Alcotest.check names "scheduled: the same value waits" [] (woke fx2 @ stalls fx2);
  Hashtbl.replace schedules ("k", "tool-1") Patchbay_wake_fate.Queued;
  queue := [ ("k", "tool-1") ];
  let st3, fx3 = step st2 (tool_succeeded ~n:3) in
  Alcotest.check names "queued while a chat turn runs: it still waits" []
    (woke fx3 @ stalls fx3);
  batch := [ ("k", "tool-1") ];
  let _, fx4 = step st3 (tool_succeeded ~n:4) in
  Alcotest.check names "the turn that read it is running: the same value stalls"
    [ "keeper:k" ] (stalls fx4)

(* --- A Keeper holds an envelope through one wake (§7.8, §7.14) --- *)

let drain ~world ?(rosters = []) ~group_id ~keeper_name st =
  let st', drained =
    Patchbay_engine.drain_group_on_member_idle ~wakes:(world_fates world)
      ~rosters ~group_id ~keeper_name st
  in
  world_sent world drained;
  (st', drained)

let roster group members : Patchbay_engine.group_roster =
  { group_id = group; members; reading = Patchbay_engine.Every_member_read }

let submitted_by ~n ~task ~actor =
  produced
    (Patchbay_producer.Task_moved
       {
         event_id = Printf.sprintf "submit-%d" n;
         task_id = task;
         move = Patchbay_producer.Submitted;
         revision_digest = Printf.sprintf "content-%d" n;
         actor = Some actor;
       })

(* Every wake in [effects] as keeper<event>[cables]. *)
let wakes_with_cables effects =
  List.filter_map
    (function
      | Patchbay_engine.Wake_keeper
          { keeper_name; envelope; sources = first, rest; _ } ->
          Some
            (Printf.sprintf "%s<%s>[%s]" keeper_name envelope.event_id
               (String.concat ","
                  (List.map
                     (fun (src : Patchbay_engine.cable_source) -> src.cable_id)
                     (first :: rest))))
      | Patchbay_engine.Enqueued_group_inbox _
      | Patchbay_engine.Announce_stall _
      | Patchbay_engine.Emit_derived_trigger _
      | Patchbay_engine.Quorum_understaffed _
      | Patchbay_engine.Trigger_addon_refresh _
      | Patchbay_engine.Trigger_addon_act _
      | Patchbay_engine.Trigger_fusion_deliberate _ ->
          None)
    effects

let inbox_ids st group =
  List.map
    (fun (item : Patchbay_engine.group_inbox_item) -> item.envelope.event_id)
    (Patchbay_engine.group_inbox st ~group_id:group)

(* What the sent wake of [cable] waits on, as the state writes it. *)
let awaiting_of st ~cable =
  List.filter_map
    (fun row ->
      let open Yojson.Safe.Util in
      if String.equal (member "cable_id" row |> to_string) cable then
        Some (Yojson.Safe.to_string (member "awaiting" row))
      else None)
    (state_rows "sent_wakes" st)

(* [st] written and read back, byte for byte. *)
let read_back st =
  let wire = Patchbay_engine.state_to_yojson st in
  match Patchbay_engine.state_of_yojson wire with
  | Ok restored ->
      Alcotest.(check string) "the state reads back as written"
        (Yojson.Safe.to_string wire)
        (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson restored));
      restored
  | Error msg -> Alcotest.failf "the state did not read back: %s" msg

let busy_member name = (name, Patchbay_engine.Member_busy)
let idle_member name = (name, Patchbay_engine.Member_idle)

(* A direct cable woke a, so a holds the envelope. The cable into a's group
   reaches a too and joins that wake: no item is queued, as none could ever
   be handed to a member that already has its envelope, and the group's
   cable is free again once a takes the wake and progress comes. *)
let test_a_group_cable_joins_the_wake_a_direct_cable_sent () =
  let g = slug "g" in
  let patch =
    parse_patch ~id:"p"
      {|
[patch]
name = "P"

[[cables]]
id = "submit-to-a"
from = "domain:tasks.out.task_submitted"
to = "keeper:a.in.inbox"
wake = "now"

[[cables]]
id = "submit-to-g"
from = "domain:tasks.out.task_submitted"
to = "group:g.in.dispatch_one"
wake = "now"
|}
  in
  let world = wake_world () in
  let busy = stepper ~world ~rosters:[ roster g [ busy_member "a" ] ] patch in
  let idle = stepper ~world ~rosters:[ roster g [ idle_member "a" ] ] patch in
  let st1, fx1 = busy Patchbay_engine.empty_state (task_submitted ~n:1 ~task:"task-1" ()) in
  Alcotest.check names "one wake for a, with both cables"
    [ "a<submit-1>[submit-to-a,submit-to-g]" ] (wakes_with_cables fx1);
  Alcotest.check names "nothing is queued" [] (inbox_ids st1 g);
  Alcotest.check names "the group's cable waits on a's wake"
    [ {|{"kind":"turn","wakes":[{"keeper":"a","wake_id":"submit-1"}]}|} ]
    (awaiting_of st1 ~cable:"submit-to-g");
  let st1 = read_back st1 in
  let st2 =
    counted
      (counted (started world st1 "a") ~keeper:"a" ~task:"task-a" ~content:"a-1")
      ~keeper:"author" ~task:"task-w" ~content:"w-1"
  in
  let st3, fx3 = idle st2 (task_submitted ~n:2 ~task:"task-1" ()) in
  Alcotest.check names "progress lets both cables deliver again, in one wake"
    [ "a<submit-2>[submit-to-a,submit-to-g]" ] (wakes_with_cables fx3);
  Alcotest.check names "and nothing waits in the inbox" [] (inbox_ids st3 g)

(* A broadcast tells the whole panel; a review cable that leaves the author
   out asks one member. The only member it may ask already holds the
   envelope from the broadcast, so the review joins that member's wake
   instead of waiting in the inbox for a member that never comes. *)
let test_a_review_behind_a_broadcast_joins_the_reviewers_wake () =
  let g = slug "g" in
  let patch =
    parse_patch ~id:"panel"
      {|
[patch]
name = "Panel"

[[cables]]
id = "notify-all"
from = "domain:tasks.out.task_submitted"
to = "group:g.in.broadcast"
wake = "now"

[[cables]]
id = "review-one"
from = "domain:tasks.out.task_submitted"
to = "group:g.in.dispatch_one"
wake = "now"
exclude_actor = true
|}
  in
  let world = wake_world () in
  let busy =
    stepper ~world ~rosters:[ roster g [ busy_member "a"; busy_member "b" ] ] patch
  in
  let idle =
    stepper ~world ~rosters:[ roster g [ idle_member "a"; idle_member "b" ] ] patch
  in
  let st1, fx1 = busy Patchbay_engine.empty_state (submitted_by ~n:1 ~task:"task-1" ~actor:"a") in
  Alcotest.check names "the broadcast wakes both; the review joins b's wake"
    [ "a<submit-1>[notify-all]"; "b<submit-1>[notify-all,review-one]" ]
    (wakes_with_cables fx1);
  Alcotest.check names "nothing is queued" [] (inbox_ids st1 g);
  let rec rounds st n acc =
    if n > 3 then (st, List.rev acc)
    else
      let st =
        counted
          (counted
             (started world (started world st "a") "b")
             ~keeper:"a" ~task:"task-a" ~content:(Printf.sprintf "a-%d" n))
          ~keeper:"b" ~task:"task-b" ~content:(Printf.sprintf "b-%d" n)
      in
      let st', fx = idle st (submitted_by ~n ~task:"task-1" ~actor:"a") in
      rounds st' (n + 1) (wakes_with_cables fx :: acc)
  in
  let st3, later = rounds st1 2 [] in
  Alcotest.(check (list names)) "every round reaches b through both cables"
    [
      [ "a<submit-2>[notify-all]"; "b<submit-2>[notify-all,review-one]" ];
      [ "a<submit-3>[notify-all]"; "b<submit-3>[notify-all,review-one]" ];
    ]
    later;
  Alcotest.check names "and no review waits in the inbox" [] (inbox_ids st3 g)

(* a, idle again, takes the oldest item when the next routing comes, and
   counts as busy for the rest of that routing: it is handed one item, and
   the envelope routed now waits behind the other. *)
let test_one_routing_hands_a_member_one_item () =
  let g = slug "g" in
  let patch = review_patch ~exclude_actor:false in
  let world = wake_world () in
  let busy = stepper ~world ~rosters:[ roster g [ busy_member "a" ] ] patch in
  let idle = stepper ~world ~rosters:[ roster g [ idle_member "a" ] ] patch in
  let st1, _ = busy Patchbay_engine.empty_state (submitted_by ~n:1 ~task:"task-1" ~actor:"x") in
  let st2, _ = busy st1 (submitted_by ~n:2 ~task:"task-2" ~actor:"x") in
  Alcotest.check names "two items wait" [ "submit-1"; "submit-2" ] (inbox_ids st2 g);
  let st3, fx3 = idle st2 (submitted_by ~n:3 ~task:"task-3" ~actor:"x") in
  Alcotest.check names "a takes the oldest item only"
    [ "a<submit-1>[submit-to-review]" ] (wakes_with_cables fx3);
  Alcotest.check names "the rest wait, the new one behind them"
    [ "submit-2"; "submit-3" ] (inbox_ids st3 g)

let two_dispatch_cables ~id =
  parse_patch ~id
    {|
[patch]
name = "Two"

[[cables]]
id = "c0"
from = "tool:masc_tasks.out.succeeded"
to = "group:g.in.dispatch_one"
wake = "now"

[[cables]]
id = "c1"
from = "domain:tasks.out.task_submitted"
to = "group:g.in.dispatch_one"
wake = "now"

[[cables]]
id = "c2"
from = "domain:tasks.out.task_submitted"
to = "group:g.in.dispatch_one"
wake = "now"
|}

let tool_by ~n ~actor =
  produced
    (Patchbay_producer.Tool_settled
       {
         event_id = Printf.sprintf "tool-%d" n;
         tool_name = "masc_tasks";
         outcome = Patchbay_producer.Succeeded;
         actor = Some actor;
       })

(* Two dispatch_one cables carry one envelope into a group with two idle
   members. The group gives it to one member, whose wake names both
   cables. *)
let test_two_dispatch_cables_give_an_envelope_to_one_member () =
  let g = slug "g" in
  let step =
    stepper ~world:(wake_world ())
      ~rosters:[ roster g [ idle_member "a"; idle_member "b" ] ]
      (two_dispatch_cables ~id:"two")
  in
  let _, fx = step Patchbay_engine.empty_state (submitted_by ~n:1 ~task:"task-1" ~actor:"x") in
  Alcotest.check names "one member, both cables" [ "a<submit-1>[c1,c2]" ]
    (wakes_with_cables fx)

(* a goes idle and takes the waiting tool item, so it is busy when c1 and c2
   carry the submit: the submit is queued once, for both cables, and the
   next member to drain takes it. a, draining after its turn, finds nothing
   more. *)
let test_an_item_queued_in_a_step_goes_to_one_member () =
  let g = slug "g" in
  let patch = two_dispatch_cables ~id:"two" in
  let world = wake_world () in
  let step members = stepper ~world ~rosters:[ roster g members ] patch in
  let st1, _ =
    step [ busy_member "a"; busy_member "b" ] Patchbay_engine.empty_state
      (tool_by ~n:1 ~actor:"x")
  in
  Alcotest.check names "tool-1 waits" [ "tool-1" ] (inbox_ids st1 g);
  let st2, fx2 =
    step [ idle_member "a"; busy_member "b" ] st1 (submitted_by ~n:2 ~task:"task-2" ~actor:"x")
  in
  Alcotest.check names "a takes tool-1 and nothing else" [ "a<tool-1>[c0]" ]
    (wakes_with_cables fx2);
  Alcotest.check names "submit-2 waits once" [ "submit-2" ] (inbox_ids st2 g);
  let st3, by_b = drain ~world ~group_id:g ~keeper_name:"b" st2 in
  Alcotest.check names "b takes submit-2 for both cables" [ "b<submit-2>[c1,c2]" ]
    (wakes_with_cables by_b);
  turn_starts world "a";
  let _, by_a = drain ~world ~group_id:g ~keeper_name:"a" st3 in
  Alcotest.check names "a finds nothing left" [] (wakes_with_cables by_a)

(* The same in a group of one: a takes tool-1 and the submit waits for a's
   next drain, where a takes it. No item is left that no member may take. *)
let test_a_one_member_group_strands_no_item () =
  let g = slug "g" in
  let patch = two_dispatch_cables ~id:"solo" in
  let world = wake_world () in
  let step members = stepper ~world ~rosters:[ roster g members ] patch in
  let st1, _ = step [ busy_member "a" ] Patchbay_engine.empty_state (tool_by ~n:1 ~actor:"x") in
  let st2, fx2 = step [ idle_member "a" ] st1 (submitted_by ~n:2 ~task:"task-2" ~actor:"x") in
  Alcotest.check names "a takes tool-1" [ "a<tool-1>[c0]" ] (wakes_with_cables fx2);
  turn_starts world "a";
  let st3, by_a = drain ~world ~group_id:g ~keeper_name:"a" st2 in
  Alcotest.check names "a's next drain takes submit-2" [ "a<submit-2>[c1,c2]" ]
    (wakes_with_cables by_a);
  Alcotest.check names "nothing waits for good" [] (inbox_ids st3 g)

(* The group's cable queued the submit before the direct cable woke a with
   it. Once a's turn has taken that wake, a still holds the envelope: its
   drain takes the item into that wake and sends no second one, and the
   group's cable waits on the wake a's turn took. *)
let test_a_member_whose_turn_took_the_envelope_takes_its_item_in () =
  let g = slug "g" in
  let patch =
    parse_patch ~id:"p"
      {|
[patch]
name = "P"

[[cables]]
id = "submit-to-g"
from = "domain:tasks.out.task_submitted"
to = "group:g.in.dispatch_one"
wake = "now"

[[cables]]
id = "submit-to-a"
from = "domain:tasks.out.task_submitted"
to = "keeper:a.in.inbox"
wake = "now"
|}
  in
  let world = wake_world () in
  let busy = stepper ~world ~rosters:[ roster g [ busy_member "a" ] ] patch in
  let st1, fx1 = busy Patchbay_engine.empty_state (task_submitted ~n:1 ~task:"task-1" ()) in
  Alcotest.check names "the item is queued, then a is woken directly"
    [ "a<submit-1>[submit-to-a]" ] (wakes_with_cables fx1);
  Alcotest.check names "the item waits" [ "submit-1" ] (inbox_ids st1 g);
  turn_starts world "a";
  let st2, by_a = drain ~world ~group_id:g ~keeper_name:"a" st1 in
  Alcotest.check names "a's turn took the envelope: no second wake" []
    (wakes_with_cables by_a);
  Alcotest.check names "the item left the inbox" [] (inbox_ids st2 g);
  Alcotest.check names "the group's cable waits on the wake a took"
    [ {|{"kind":"turn","wakes":[{"keeper":"a","wake_id":"submit-1"}]}|} ]
    (awaiting_of st2 ~cable:"submit-to-g")

(* Two patches with a cable of the same id queue one envelope into one
   group: one item names both. It reads back as written, and the member
   that takes it is woken once for both patches. *)
let test_an_item_two_patches_queued_reads_back () =
  let g = slug "g" in
  let patch id =
    parse_patch ~id
      (Printf.sprintf
         {|
[patch]
name = "%s"

[[cables]]
id = "same-id"
from = "domain:tasks.out.task_submitted"
to = "group:g.in.dispatch_one"
wake = "at_tick"
exclude_actor = true
|}
         id)
  in
  let world = wake_world () in
  let st1, fx1 =
    Patchbay_engine.step_trigger ~wakes:(world_fates world)
      ~patches:[ patch "p-one"; patch "p-two" ]
      ~eval_gate:(fun _ -> true)
      ~rosters:[ roster g [ busy_member "a"; busy_member "b" ] ]
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      Patchbay_engine.empty_state
      (submitted_by ~n:1 ~task:"task-1" ~actor:"a")
  in
  world_sent world fx1;
  Alcotest.check names "one item" [ "submit-1" ] (inbox_ids st1 g);
  let st1 = read_back st1 in
  let st2, by_b = drain ~world ~group_id:g ~keeper_name:"b" st1 in
  Alcotest.check names "b takes it for both patches" [ "b<submit-1>[same-id,same-id]" ]
    (wakes_with_cables by_b);
  Alcotest.(check (list string)) "each patch's cable waits on b's wake"
    [
      {|{"kind":"turn","wakes":[{"keeper":"b","wake_id":"|}
      ^ Patchbay_engine.inbox_item_id ~group_id:g ~event_id:"submit-1"
      ^ {|"}]}|};
    ]
    (List.sort_uniq String.compare (awaiting_of st2 ~cable:"same-id"));
  ignore (read_back st2 : Patchbay_engine.state)

(* Every wake in [effects] as keeper<event>/mode. *)
let wakes_with_modes effects =
  List.filter_map
    (function
      | Patchbay_engine.Wake_keeper { keeper_name; envelope; wake; _ } ->
          Some
            (Printf.sprintf "%s<%s>/%s" keeper_name envelope.event_id
               (Patchbay_first_class.wake_mode_to_string wake))
      | Patchbay_engine.Enqueued_group_inbox _
      | Patchbay_engine.Announce_stall _
      | Patchbay_engine.Emit_derived_trigger _
      | Patchbay_engine.Quorum_understaffed _
      | Patchbay_engine.Trigger_addon_refresh _
      | Patchbay_engine.Trigger_addon_act _
      | Patchbay_engine.Trigger_fusion_deliberate _ ->
          None)
    effects

(* A [carry] wake starts no turn, so a member handed a carry item is still
   idle and its drain goes on to the next item. It stops at the first item
   that brings a turn: the carry item behind that one waits for the idle
   drain after the turn (RFC stages §7.8). *)
let test_an_idle_member_handed_a_carry_item_takes_the_next () =
  let g = slug "g" in
  let patch =
    parse_patch ~id:"carry-first"
      {|
[patch]
name = "Carry first"

[[cables]]
id = "x-to-g"
from = "keeper:x.out.turn_closed"
to = "group:g.in.dispatch_one"
wake = "carry"

[[cables]]
id = "y-to-g"
from = "keeper:y.out.turn_closed"
to = "group:g.in.dispatch_one"
wake = "now"

[[cables]]
id = "z-to-g"
from = "keeper:z.out.turn_closed"
to = "group:g.in.dispatch_one"
wake = "carry"
|}
  in
  let world = wake_world () in
  let busy = stepper ~world ~rosters:[ roster g [ busy_member "a" ] ] patch in
  let st1, _ = busy Patchbay_engine.empty_state (turn_closed ~n:1 ~keeper:"x") in
  let st2, _ = busy st1 (turn_closed ~n:2 ~keeper:"y") in
  let st3, _ = busy st2 (turn_closed ~n:3 ~keeper:"z") in
  Alcotest.check names "three items wait" [ "closed-1"; "closed-2"; "closed-3" ]
    (inbox_ids st3 g);
  let st4, by_a = drain ~world ~group_id:g ~keeper_name:"a" st3 in
  Alcotest.check names "a takes the carry item, then the now item"
    [ "a<closed-1>/carry"; "a<closed-2>/now" ] (wakes_with_modes by_a);
  Alcotest.check names "the carry item behind the now one waits for a's turn"
    [ "closed-3" ] (inbox_ids st4 g);
  turn_starts world "a";
  let st5, by_a = drain ~world ~group_id:g ~keeper_name:"a" st4 in
  Alcotest.check names "a's next drain takes it" [ "a<closed-3>/carry" ]
    (wakes_with_modes by_a);
  Alcotest.check names "nothing waits" [] (inbox_ids st5 g)

let addon_card ~event_id =
  produced
    (Patchbay_producer.Addon_output_committed
       {
         event_id;
         run_id = "run1";
         installation_id = "pub";
         output_id = "card";
         output_ref =
           {
             Patchbay_first_class.kind = Patchbay_first_class.Addon_output_ref;
             id = "run1/pub:card";
             revision_digest = "rev-1";
           };
       })

(* An add-on output sent again under its event id (§7.6) comes while its
   group item still waits. A carry cable routed first sends the member a
   carry wake with that envelope. The waiting [now] item then leaves into
   that wake, which this routing sent, so it joins the wake's effect: the
   member gets one wake, [now], for both cables. *)
let test_an_item_joining_a_wake_of_this_routing_keeps_its_urgency () =
  let g = slug "g" in
  let group_patch =
    parse_patch ~id:"to-group"
      {|
[patch]
name = "To group"

[[cables]]
id = "card-to-g"
from = "addon:run1/pub.out.card"
to = "group:g.in.dispatch_one"
wake = "now"
|}
  in
  let carry_patch =
    parse_patch ~id:"carry-k"
      {|
[patch]
name = "Carry to k"

[[cables]]
id = "card-carry-k"
from = "addon:run1/pub.out.card"
to = "keeper:k.in.inbox"
wake = "carry"
|}
  in
  let world = wake_world () in
  let step ~patches members st env =
    let st', fx =
      Patchbay_engine.step_trigger ~wakes:(world_fates world) ~patches
        ~eval_gate:(fun _ -> true)
        ~rosters:[ roster g members ]
        ~owner_of_subject:(fun ~subject_key:_ -> None)
        st env
    in
    world_sent world fx;
    (st', fx)
  in
  let env = addon_card ~event_id:"addon-out-1" in
  let st1, fx1 =
    step ~patches:[ group_patch ] [ busy_member "k" ] Patchbay_engine.empty_state
      env
  in
  Alcotest.check names "k is busy: nobody is woken" [] (wakes_with_modes fx1);
  Alcotest.check names "the item waits" [ "addon-out-1" ] (inbox_ids st1 g);
  let st2, fx2 =
    step ~patches:[ carry_patch; group_patch ] [ idle_member "k" ] st1 env
  in
  Alcotest.check names "k is woken once, now" [ "k<addon-out-1>/now" ]
    (wakes_with_modes fx2);
  Alcotest.check names "for both cables"
    [ "k<addon-out-1>[card-carry-k,card-to-g]" ]
    (wakes_with_cables fx2);
  Alcotest.check names "the item left" [] (inbox_ids st2 g)

(* A Keeper name may hold '.' (Keeper_id). An item the state keeps names its
   envelope's source, the Keeper whose turn closed, and the state reads back
   as written: the source is written by its parts, not as a jack string. *)
let test_a_dotted_keeper_name_reads_back () =
  let g = slug "g" in
  let h = slug "h" in
  let patch =
    parse_patch ~id:"dotted"
      {|
[patch]
name = "Dotted"

[[cables]]
id = "g-to-h"
from = "group:g.out.turn_closed"
to = "group:h.in.dispatch_one"
wake = "now"
|}
  in
  let world = wake_world () in
  let rosters = [ roster g [ idle_member "a.b" ]; roster h [ busy_member "c" ] ] in
  let st1, _ =
    stepper ~world ~rosters patch Patchbay_engine.empty_state
      (turn_closed ~n:1 ~keeper:"a.b")
  in
  Alcotest.check names "a.b's turn_closed waits in h" [ "closed-1" ]
    (inbox_ids st1 h);
  let st1 = read_back st1 in
  let _, by_c = drain ~world ~group_id:h ~keeper_name:"c" st1 in
  Alcotest.check names "c takes it after the read" [ "c<closed-1>/now" ]
    (wakes_with_modes by_c)

let approved_by ~event_id ~task ~actor =
  produced
    (Patchbay_producer.Verdict_given
       {
         event_id;
         task_id = task;
         verification_id = "v-" ^ event_id;
         verdict = Patchbay_signal.Verdict_approved;
         producer = Some "author";
         actor = Some actor;
       })

(* A Join's release takes its id from the arrivals it releases and its actor
   from the one that completes it. The same arrivals sent again in the other
   order complete it through the other sender. While the first release still
   waits in a busy group, the second must leave a state that reads back. *)
let test_a_join_released_again_in_the_other_order_reads_back () =
  let g = slug "g" in
  let patch =
    parse_patch ~id:"join-resend"
      {|
[patch]
name = "Join resend"

[[utilities]]
id = "pair"
kind = "join"
slots = ["a", "b"]

[[cables]]
id = "submit-a"
from = "domain:tasks.out.task_submitted"
to = "utility:pair.in.slot:a"

[[cables]]
id = "approve-b"
from = "domain:verifier.out.verdict_approved"
to = "utility:pair.in.slot:b"

[[cables]]
id = "pair-to-g"
from = "utility:pair.out.fire"
to = "group:g.in.dispatch_one"
wake = "now"
|}
  in
  let world = wake_world () in
  let busy = stepper ~world ~rosters:[ roster g [ busy_member "m" ] ] patch in
  let submit = submitted_by ~n:1 ~task:"task-1" ~actor:"author" in
  let approve = approved_by ~event_id:"verdict-1" ~task:"task-1" ~actor:"verifier" in
  let st1, _ = busy Patchbay_engine.empty_state submit in
  let st2, _ = busy st1 approve in
  let first = inbox_ids st2 g in
  Alcotest.(check int) "the release waits in g" 1 (List.length first);
  let st2 = read_back st2 in
  let st3, _ = busy st2 approve in
  let st4, _ = busy st3 submit in
  Alcotest.(check int) "the second release waits as its own item" 2
    (List.length (inbox_ids st4 g));
  ignore (read_back st4 : Patchbay_engine.state)

(* A cable is its patch, its id and its definition. The dashboard can give
   a new cable the id of one it deleted: the new cable starts with no record,
   so the old cable's held value does not block it. A cable whose definition
   stays keeps its record, and a deleted cable's rows leave the state. *)
let test_a_cable_redefined_under_the_same_id_starts_with_no_record () =
  let world = wake_world () in
  let now_patch = tool_loop_patch ~wake:"now" in
  let step patch = stepper ~world patch in
  let st1, _ = step now_patch Patchbay_engine.empty_state (tool_succeeded ~n:1) in
  let st2, fx2 =
    step (tool_loop_patch ~wake:"now") (started world st1 "k") (tool_succeeded ~n:2)
  in
  Alcotest.check names "the same definition keeps its record: the value stalls"
    [ "keeper:k" ] (stalls fx2);
  let st3, fx3 =
    step (tool_loop_patch ~wake:"at_tick") st2 (tool_succeeded ~n:3)
  in
  Alcotest.check names "the same id with another wake mode has no record: k is woken"
    [ "k" ] (woke fx3);
  Alcotest.check names "and nothing stalls" [] (stalls fx3);
  let without =
    parse_patch ~id:"tool-loop"
      {|
[patch]
name = "Tool loop"

[[cables]]
id = "k-stalled"
from = "keeper:k.out.stalled"
to = "keeper:ops.in.inbox"
wake = "now"
|}
  in
  let st4, _ = step without st3 (tool_succeeded ~n:4) in
  let st4 = read_back st4 in
  Alcotest.check names "a deleted cable holds no value" [] (held_keys st4);
  Alcotest.check names "and waits on no wake" [] (sent_keys st4);
  Alcotest.(check bool) "and has no last activity" true
    (Option.is_none
       (Patchbay_engine.cable_last_activity st4 ~patch_id:"tool-loop"
          ~cable_id:"tool-to-k"))

(* §7.8: an item no member of its group can take does not stay. g lost its
   only member while the submit waited there: the item leaves the inbox with
   its cable's wait and value. When w joins g, the next submit reaches w as
   itself, not behind the old item. *)
let test_an_item_no_member_can_take_leaves_with_its_wait () =
  let g = slug "g" in
  let patch =
    parse_patch ~id:"rev"
      {|
[patch]
name = "rev"

[[cables]]
id = "x-to-g"
from = "keeper:x.out.task_submitted"
to = "group:g.in.dispatch_one"
wake = "now"
|}
  in
  let world = wake_world () in
  let step rosters = stepper ~world ~rosters patch in
  let submit n = submitted_by ~n ~task:"task-1" ~actor:"x" in
  let st1, _ =
    step [ roster g [ ("y", Patchbay_engine.Member_busy) ] ]
      Patchbay_engine.empty_state (submit 1)
  in
  Alcotest.(check int) "the submit waits in g's inbox" 1
    (List.length (Patchbay_engine.group_inbox st1 ~group_id:g));
  Alcotest.check names "and its cable waits on it" [ "rev/x-to-g/task-1" ]
    (sent_keys st1);
  let st2, fx2 = step [] st1 (submit 2) in
  Alcotest.check names "with no one in g, nothing is delivered" []
    (woke fx2 @ stalls fx2);
  Alcotest.(check int) "the item no one can take leaves the inbox" 0
    (List.length (Patchbay_engine.group_inbox st2 ~group_id:g));
  Alcotest.check names "and its cable waits on nothing" [] (sent_keys st2);
  Alcotest.check names "and holds no value" [] (held_keys st2);
  let st3, fx3 =
    step [ roster g [ ("w", Patchbay_engine.Member_idle) ] ] (read_back st2)
      (submit 3)
  in
  Alcotest.check names "w takes the new submit itself" [ "w<submit-3>" ]
    (woke_with fx3);
  Alcotest.(check int) "and nothing waits in g" 0
    (List.length (Patchbay_engine.group_inbox st3 ~group_id:g))

(* §7.8: an event read again under its own id, as a producer replays it
   after a restart, is not a second value. r's turn took the wake the event
   made; the replay is held back quietly, so no stall is announced. *)
let test_a_replayed_event_is_not_a_repeat () =
  let patch =
    parse_patch ~id:"replay"
      {|
[patch]
name = "replay"

[[cables]]
id = "a-to-r"
from = "keeper:a.out.task_submitted"
to = "keeper:r.in.inbox"
wake = "now"

[[cables]]
id = "r-stalled"
from = "keeper:r.out.stalled"
to = "keeper:ops.in.inbox"
wake = "now"
|}
  in
  let world = wake_world () in
  let step = stepper ~world patch in
  let submit = submitted_by ~n:1 ~task:"task-1" ~actor:"a" in
  let st1, fx1 = step Patchbay_engine.empty_state submit in
  Alcotest.check names "the event wakes r" [ "r" ] (woke fx1);
  let st2, fx2 = step (started world st1 "r") submit in
  Alcotest.check names "its replay wakes no one and stalls nothing" []
    (woke fx2 @ stalls fx2);
  Alcotest.(check string) "and changes nothing the delivery recorded"
    (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson st1))
    (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson st2));
  let _, fx3 = step st2 (submitted_by ~n:2 ~task:"task-1" ~actor:"a") in
  Alcotest.check names "a new event with a new value wakes r again" [ "r" ]
    (woke fx3)

(* Cable RFC §6.2-3: two cables from one source into r block on one value
   together. The notice names both and is routed once, so the add-on that
   listens to r's stalls is refreshed once. A Keeper listener would hide a
   second routing in its held wake; an add-on target has none. *)
let test_two_cables_blocked_together_refresh_a_stall_listener_once () =
  let patch =
    parse_patch ~id:"pair"
      {|
[patch]
name = "pair"
operator_authority = true

[[cables]]
id = "a-to-r"
from = "keeper:a.out.task_submitted"
to = "keeper:r.in.inbox"
wake = "now"

[[cables]]
id = "a-to-r-too"
from = "keeper:a.out.task_submitted"
to = "keeper:r.in.inbox"
wake = "now"

[[cables]]
id = "r-stalled"
from = "keeper:r.out.stalled"
to = "addon:run1/watch.in.refresh"
wake = "now"
|}
  in
  let world = wake_world () in
  let step = stepper ~world patch in
  let st1, fx1 =
    step Patchbay_engine.empty_state (submitted_by ~n:1 ~task:"task-1" ~actor:"a")
  in
  Alcotest.check names "one wake of r for both cables" [ "r" ] (woke fx1);
  let again =
    { (submitted_by ~n:1 ~task:"task-1" ~actor:"a") with event_id = "submit-1-again" }
  in
  let _, fx2 = step (started world st1 "r") again in
  let refreshes =
    List.filter_map
      (function
        | Patchbay_engine.Trigger_addon_refresh { cable_id; _ } -> Some cable_id
        | Patchbay_engine.Wake_keeper _ | Patchbay_engine.Enqueued_group_inbox _
        | Patchbay_engine.Announce_stall _ | Patchbay_engine.Emit_derived_trigger _
        | Patchbay_engine.Quorum_understaffed _
        | Patchbay_engine.Trigger_addon_act _
        | Patchbay_engine.Trigger_fusion_deliberate _ ->
            None)
      fx2
  in
  Alcotest.check names "one notice from r" [ "keeper:r" ] (stalls fx2);
  Alcotest.check names "the add-on is refreshed once" [ "r-stalled" ] refreshes

(* §7.8: a Keeper holds an envelope through one wake. y took the submit
   from g's inbox, then moved to h, where the same submit also waits. The
   wake g handed y still holds it, so h's item joins that wake: y is not woken
   a second time for it. *)
let test_a_keeper_that_moved_groups_still_holds_its_wake () =
  let g = slug "g" and h = slug "h" in
  let patch =
    parse_patch ~id:"two-desks"
      {|
[patch]
name = "two desks"

[[cables]]
id = "x-to-g"
from = "keeper:x.out.task_submitted"
to = "group:g.in.dispatch_one"
wake = "now"

[[cables]]
id = "x-to-h"
from = "keeper:x.out.task_submitted"
to = "group:h.in.dispatch_one"
wake = "now"
|}
  in
  let world = wake_world () in
  let busy =
    [
      roster g [ ("y", Patchbay_engine.Member_busy) ];
      roster h [ ("z", Patchbay_engine.Member_busy) ];
    ]
  in
  let st1, _ =
    stepper ~world ~rosters:busy patch Patchbay_engine.empty_state
      (submitted_by ~n:1 ~task:"task-1" ~actor:"x")
  in
  let st2, fx2 =
    drain ~world
      ~rosters:
        [
          roster g [ ("y", Patchbay_engine.Member_idle) ];
          roster h [ ("z", Patchbay_engine.Member_busy) ];
        ]
      ~group_id:g ~keeper_name:"y" st1
  in
  Alcotest.check names "y takes the submit from g" [ "y" ] (woke fx2);
  let _, fx3 =
    drain ~world
      ~rosters:
        [
          roster g [ ("w", Patchbay_engine.Member_busy) ];
          roster h
            [ ("y", Patchbay_engine.Member_idle); ("z", Patchbay_engine.Member_busy) ];
        ]
      ~group_id:h ~keeper_name:"y" st2
  in
  Alcotest.check names "in h, y is not woken again for it" [] (woke fx3)

(* §7.5: a deleted Task and a deleted Keeper leave no rows. The Task's
   compared values, sent wakes and progress go; then the Keeper's, so a
   Keeper made again under the same name closes its first turn as a first,
   not as a repeat of the old one's. *)
let test_a_deleted_task_and_keeper_leave_no_rows () =
  let patch =
    parse_patch ~id:"desk"
      {|
[patch]
name = "Desk"

[[cables]]
id = "submit-to-r"
from = "domain:tasks.out.task_submitted"
to = "keeper:r.in.inbox"
wake = "now"

[[cables]]
id = "r-again"
from = "keeper:r.out.turn_closed"
to = "keeper:r.in.inbox"
wake = "now"
|}
  in
  let world = wake_world () in
  let step = stepper ~world patch in
  let progress_rows field st =
    Yojson.Safe.Util.(
      Patchbay_engine.state_to_yojson st |> member "progress" |> member field
      |> to_list |> List.length)
  in
  let st1, fx1 =
    step Patchbay_engine.empty_state (task_submitted ~n:1 ~task:"task-1" ())
  in
  Alcotest.check names "the submit wakes r" [ "r" ] (woke fx1);
  let st1 = counted (started world st1 "r") ~keeper:"r" ~task:"task-1" ~content:"done-1" in
  let st2, fx2 = step st1 (turn_closed ~n:1 ~keeper:"r") in
  Alcotest.check names "r's close wakes r" [ "r" ] (woke fx2);
  let st3 = Patchbay_engine.forget_deleted_task st2 ~task_id:"task-1" in
  Alcotest.check names "the Task's compared values go" [ "desk/r-again/r" ]
    (held_keys st3);
  Alcotest.check names "the Task's sent wakes go" [ "desk/r-again/r" ]
    (sent_keys st3);
  Alcotest.(check int) "the Task's progress row goes" 0
    (progress_rows "last_contents" st3);
  let st4 = Patchbay_engine.forget_deleted_keeper st3 ~keeper_name:"r" in
  Alcotest.check names "the Keeper's compared values go" [] (held_keys st4);
  Alcotest.check names "the Keeper's sent wakes go" [] (sent_keys st4);
  Alcotest.(check int) "the Keeper's progress goes" 0 (progress_rows "keepers" st4);
  let _, fx5 = step (started world st4 "r") (turn_closed ~n:2 ~keeper:"r") in
  Alcotest.check names "a new r's first close is not a stall" [] (stalls fx5);
  Alcotest.check names "it wakes the new r" [ "r" ] (woke fx5)

(* §7.8: an item waits while its group's members cannot all be read. A
   group file that does not read, or a group listing that does not, says
   nothing about who could take the item: it neither leaves the inbox nor
   takes its cable's wait with it, and a new submit is queued, not dropped.
   Once the members read again, a member takes the first item. *)
let test_an_item_waits_while_its_members_cannot_be_read () =
  let g = slug "g" in
  let patch = review_patch ~exclude_actor:false in
  let world = wake_world () in
  let unread : Patchbay_engine.group_roster list =
    [
      {
        group_id = g;
        members = [];
        reading = Patchbay_engine.Members_unread "its group file: invalid TOML";
      };
    ]
  in
  let st1, _ =
    stepper ~world ~rosters:[ busy_roster g [ "a" ] ] patch
      Patchbay_engine.empty_state
      (task_submitted ~n:1 ~task:"task-1" ())
  in
  Alcotest.(check int) "the submit waits in g" 1 (List.length (inbox_ids st1 g));
  Alcotest.(check (list (pair string string)))
    "the engine names the group whose items wait unread"
    [ ("g", "its group file: invalid TOML") ]
    (List.map
       (fun (gid, reason) -> (Patchbay_first_class.slug_to_string gid, reason))
       (Patchbay_engine.waiting_on_unread_rosters ~rosters:unread st1));
  let st2, fx2 =
    stepper ~world ~rosters:unread patch st1
      (task_submitted ~n:2 ~task:"task-2" ())
  in
  Alcotest.check names "no one is woken" [] (woke fx2);
  Alcotest.(check int) "the first item stays and the second is queued" 2
    (List.length (inbox_ids st2 g));
  Alcotest.check names "both cables still wait"
    [ "review/submit-to-review/task-1"; "review/submit-to-review/task-2" ]
    (sent_keys st2);
  let unlisted =
    Patchbay_engine.with_unlisted_inbox_groups ~reason:"the group listing: EACCES"
      [] st2
  in
  let st3, _ =
    stepper ~world ~rosters:unlisted patch st2
      (task_submitted ~n:3 ~task:"task-3" ())
  in
  Alcotest.(check int) "with the listing unread, the items stay too" 3
    (List.length (inbox_ids st3 g));
  let _, fx4 =
    drain ~world ~rosters:[ idle_roster g [ "a" ] ] ~group_id:g ~keeper_name:"a"
      st3
  in
  Alcotest.check names "read again, a takes the first item" [ "a" ] (woke fx4)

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
          Alcotest.test_case
            "two cables blocked together refresh a stall listener once" `Quick
            test_two_cables_blocked_together_refresh_a_stall_listener_once;
          Alcotest.test_case
            "a Keeper that moved groups still holds its wake" `Quick
            test_a_keeper_that_moved_groups_still_holds_its_wake;
          Alcotest.test_case "a deleted Task and Keeper leave no rows" `Quick
            test_a_deleted_task_and_keeper_leave_no_rows;
          Alcotest.test_case
            "an item waits while its members cannot be read" `Quick
            test_an_item_waits_while_its_members_cannot_be_read;
          Alcotest.test_case "a replayed event is not a repeat" `Quick
            test_a_replayed_event_is_not_a_repeat;
          Alcotest.test_case
            "an item no member can take leaves with its wait" `Quick
            test_an_item_no_member_can_take_leaves_with_its_wait;
          Alcotest.test_case
            "a cable redefined under the same id starts with no record" `Quick
            test_a_cable_redefined_under_the_same_id_starts_with_no_record;
          Alcotest.test_case "the hold and the sent wake are one write"
            `Quick test_the_hold_and_the_sent_wake_are_one_write;
          Alcotest.test_case "a turn before the tick does not take the wake"
            `Quick test_a_turn_before_the_tick_does_not_take_the_wake;
          Alcotest.test_case "a stall listener wakes once per held value"
            `Quick test_a_stall_listener_wakes_once_per_held_value;
          Alcotest.test_case "a restart keeps what still waits" `Quick
            test_a_restart_keeps_what_still_waits;
          Alcotest.test_case "routing hands a waiting item to an idle member"
            `Quick test_routing_hands_a_waiting_item_to_an_idle_member;
          Alcotest.test_case "a group nobody can take from holds nothing"
            `Quick test_a_group_nobody_can_take_from_holds_nothing;
        ] );
      ( "one wake per envelope",
        [
          Alcotest.test_case "a group cable joins the wake a direct cable sent"
            `Quick test_a_group_cable_joins_the_wake_a_direct_cable_sent;
          Alcotest.test_case "a review behind a broadcast joins the reviewer's wake"
            `Quick test_a_review_behind_a_broadcast_joins_the_reviewers_wake;
          Alcotest.test_case "one routing hands a member one item" `Quick
            test_one_routing_hands_a_member_one_item;
          Alcotest.test_case "two dispatch cables give an envelope to one member"
            `Quick test_two_dispatch_cables_give_an_envelope_to_one_member;
          Alcotest.test_case "an item queued in a step goes to one member"
            `Quick test_an_item_queued_in_a_step_goes_to_one_member;
          Alcotest.test_case "a one-member group strands no item" `Quick
            test_a_one_member_group_strands_no_item;
          Alcotest.test_case "a member whose turn took the envelope takes its item in"
            `Quick test_a_member_whose_turn_took_the_envelope_takes_its_item_in;
          Alcotest.test_case "an item two patches queued reads back" `Quick
            test_an_item_two_patches_queued_reads_back;
          Alcotest.test_case "a dotted Keeper name reads back" `Quick
            test_a_dotted_keeper_name_reads_back;
          Alcotest.test_case
            "a Join released again in the other order reads back" `Quick
            test_a_join_released_again_in_the_other_order_reads_back;
          Alcotest.test_case "an idle member handed a carry item takes the next"
            `Quick test_an_idle_member_handed_a_carry_item_takes_the_next;
          Alcotest.test_case
            "an item joining a wake of this routing keeps its urgency" `Quick
            test_an_item_joining_a_wake_of_this_routing_keeps_its_urgency;
        ] );
      ( "server reads",
        [
          Alcotest.test_case "a wake is taken only by a turn that reads it"
            `Quick test_a_wake_is_taken_only_by_a_turn_that_reads_it;
          Alcotest.test_case "a chat turn does not end the wait" `Quick
            test_a_chat_turn_does_not_end_the_wait;
        ] );
    ]

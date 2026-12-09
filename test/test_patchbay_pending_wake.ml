(* When a cable's sent wake waits and when it stops waiting
   (RFC-patchbay-stages-first-class-modules-across-bays §7.14, "엔진이 지킬
   것"; RFC-a-patch-cable-connects-named-jacks-across-modules §6.2-2). The
   sent wake has the Sample & Hold key (patch, cable, subject, sender). It
   waits until a turn of a Keeper it woke takes it, or until it is lost on
   its way. A restart keeps it. *)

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

(* Submit number [n] of [task]. A Task pointer's revision is the event id,
   so each submit is a new value and only submit [n] read again repeats one. *)
let task_submitted ~n ~task =
  Patchbay_producer.envelope
    (Patchbay_producer.Task_moved
       {
         event_id = Printf.sprintf "submit-%d" n;
         task_id = task;
         move = Patchbay_producer.Submitted;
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
   schedules and Keeper queues ([Patchbay_wake_guard.wake_fates]). A [now]
   wake waits in its Keeper's queue and an [at_tick] wake waits for the tick
   that queues it. A turn takes what the queue holds. A pair the world never
   saw has no wake. *)
type wake_world = {
  scheduled : (string * string, unit) Hashtbl.t;
  queued : (string * string, unit) Hashtbl.t;
  taken : (string * string, unit) Hashtbl.t;
}

let wake_world () =
  {
    scheduled = Hashtbl.create 8;
    queued = Hashtbl.create 8;
    taken = Hashtbl.create 8;
  }

let world_fates w : Patchbay_wake_guard.wake_fates =
 fun ~keeper_name ~event_id ->
  let key = (keeper_name, event_id) in
  if Hashtbl.mem w.taken key then Patchbay_wake_guard.Wake_taken
  else if Hashtbl.mem w.queued key || Hashtbl.mem w.scheduled key then
    Patchbay_wake_guard.Wake_waits
  else Patchbay_wake_guard.Wake_gone

let world_sent w effects =
  List.iter
    (function
      | Patchbay_engine.Wake_keeper { keeper_name; wake; envelope; _ } -> (
          let key = (keeper_name, envelope.event_id) in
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
  move ~src:w.scheduled ~dst:None keeper;
  move ~src:w.queued ~dst:None keeper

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
   own wake, and a submit read again after its wake was taken stalls. *)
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
    step Patchbay_engine.empty_state (task_submitted ~n:1 ~task:"task-1")
  in
  Alcotest.check names "task-1 wakes its owner x" [ "x" ] (woke fx1);
  let st2, fx2 = step st1 (task_submitted ~n:2 ~task:"task-2") in
  Alcotest.check names "task-2 wakes y while x's wake is pending" [ "y" ]
    (woke fx2);
  Alcotest.check names "two subjects, two sent wakes"
    [ "owners/submit-to-owner/task-1"; "owners/submit-to-owner/task-2" ]
    (sent_keys st2);
  let st3, fx3 =
    step (started world st2 "x") (task_submitted ~n:1 ~task:"task-1")
  in
  Alcotest.check names "submit-1 read again after x's turn stalls at group:builders"
    [ "group:builders" ] (stalls fx3);
  Alcotest.check names "only the stall listener wakes" [ "ops" ] (woke fx3);
  let st4, fx4 = step st3 (task_submitted ~n:2 ~task:"task-2") in
  Alcotest.check names "submit-2 read again still waits on y's turn" []
    (woke fx4 @ stalls fx4);
  let st5, fx5 = step st4 (task_submitted ~n:1 ~task:"task-1") in
  Alcotest.check names "the stall of task-1 is announced once" []
    (woke fx5 @ stalls fx5);
  let _, fx6 = step st5 (task_submitted ~n:6 ~task:"task-1") in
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
  Alcotest.(check string) "the sent wake names its envelope and Keeper"
    {|{"kind":"turn","event_id":"tool-1","keepers":["k"]}|}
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
    busy Patchbay_engine.empty_state (task_submitted ~n:1 ~task:"task-1")
  in
  Alcotest.check names "everyone busy: the submit waits" [] (woke fx1);
  let st2, fx2 = idle st1 (task_submitted ~n:2 ~task:"task-1") in
  Alcotest.check names "a takes the waiting submit; submit-2 waits on a's turn"
    [ "a<submit-1>" ] (woke_with fx2);
  Alcotest.(check int) "the inbox is empty" 0
    (List.length (Patchbay_engine.group_inbox st2 ~group_id:g));
  let _, fx3 =
    idle (started world st2 "a") (task_submitted ~n:3 ~task:"task-1")
  in
  Alcotest.(check int) "after a's turn starts a new submit wakes a member" 1
    (List.length (woke fx3))

(* When no member can take the envelope, the cable delivers nothing, as a
   broadcast with no eligible member does: no item waits for a member that
   does not exist, and no pending wake holds the cable. *)
let test_a_group_nobody_can_take_from_holds_nothing () =
  let g = slug "g" in
  let submit n = task_submitted ~n ~task:"task-1" in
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
  | Patchbay_wake_guard.Wake_gone -> "gone"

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
  Alcotest.(check (list string)) "ends without a turn"
    [ "gone"; "gone" ]
    [
      read Patchbay_wake_fate.Never_queued;
      read Patchbay_wake_fate.Not_scheduled;
    ];
  Alcotest.(check (list string)) "a read that failed holds the cable"
    [ "waits"; "waits" ]
    [
      read Patchbay_wake_fate.Ledger_unreadable;
      read
        ~queue:(fun () -> Patchbay_wake_fate.Queue_unreadable)
        Patchbay_wake_fate.Queued;
    ];
  Alcotest.(check string) "one schedule per Keeper and envelope"
    (Patchbay_wake_fate.schedule_id ~keeper_name:"k" ~event_id:"e-1")
    (Patchbay_wake_fate.schedule_id ~keeper_name:"k" ~event_id:"e-1");
  Alcotest.(check bool) "another envelope has another schedule" false
    (String.equal
       (Patchbay_wake_fate.schedule_id ~keeper_name:"k" ~event_id:"e-1")
       (Patchbay_wake_fate.schedule_id ~keeper_name:"k" ~event_id:"e-2"))

(* The tool loop of §6.2 against a server: the same value waits while k's
   wake is scheduled and while a chat turn runs, and stalls once the turn
   that read the wake is running. *)
let test_a_chat_turn_does_not_end_the_wait () =
  let schedules = Hashtbl.create 4 in
  let queue = ref [] and batch = ref [] in
  let fates : Patchbay_wake_guard.wake_fates =
   fun ~keeper_name ~event_id ->
    Alcotest.(check string) "only k was woken" "k" keeper_name;
    Patchbay_wake_fate.fate
      ~schedule:
        (Option.value
           (Hashtbl.find_opt schedules event_id)
           ~default:Patchbay_wake_fate.Not_scheduled)
      ~on_its_way:false
      ~in_running_turn:(List.mem event_id !batch)
      ~queue:(fun () ->
        if List.mem event_id !queue then Patchbay_wake_fate.Queue_holds_it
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
        | Patchbay_engine.Wake_keeper { envelope; _ } ->
            Hashtbl.replace schedules envelope.event_id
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
  Hashtbl.replace schedules "tool-1" Patchbay_wake_fate.Queued;
  queue := [ "tool-1" ];
  let st3, fx3 = step st2 (tool_succeeded ~n:3) in
  Alcotest.check names "queued while a chat turn runs: it still waits" []
    (woke fx3 @ stalls fx3);
  batch := [ "tool-1" ];
  let _, fx4 = step st3 (tool_succeeded ~n:4) in
  Alcotest.check names "the turn that read it is running: the same value stalls"
    [ "keeper:k" ] (stalls fx4)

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
      ( "server reads",
        [
          Alcotest.test_case "a wake is taken only by a turn that reads it"
            `Quick test_a_wake_is_taken_only_by_a_turn_that_reads_it;
          Alcotest.test_case "a chat turn does not end the wait" `Quick
            test_a_chat_turn_does_not_end_the_wait;
        ] );
    ]

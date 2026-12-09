(* A cable remembers what it delivered per subject and per sender: the
   Keeper whose act made the envelope (cable RFC §6.2-1, user decision
   2026-12-09). Without progress a cable delivers once for each sender and
   then stops, so two Keepers that wake each other stop after each has sent
   once, and one sender's wake never holds back another sender. *)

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

let counted st ~keeper ~task ~content =
  match
    Patchbay_engine.record_progress st ~keeper_name:keeper
      ~kind:Patchbay_progress.Task ~ref_id:task ~content_digest:content
  with
  | Ok (st', Patchbay_wake_laws.Count_progress) -> st'
  | Ok (_, Patchbay_wake_laws.Skip_progress) ->
      Alcotest.failf "expected %s %s %s to count" keeper task content
  | Error msg -> Alcotest.failf "record_progress failed: %s" msg

let names = Alcotest.(list string)
let idle = Patchbay_engine.Member_idle
let busy = Patchbay_engine.Member_busy

let pair_rosters ~a ~b : Patchbay_engine.group_roster list =
  [ { group_id = slug "pair"; members = [ ("a", a); ("b", b) ]; reading = Patchbay_engine.Every_member_read } ]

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
let ping_pong ~world ~first st0 ~from_call =
  let step =
    stepper ~world ~rosters:(pair_rosters ~a:idle ~b:idle)
      (call_wakes_the_other ~port:"dispatch_one")
  in
  let rec go st n caller rounds =
    if n > from_call + 6 then
      (List.rev ("still running" :: rounds), st)
    else
      let st', fx = step st (tool_succeeded ~n ~keeper:caller) in
      match woke fx with
      | [ next ] ->
          go (started world st' next) (n + 1) next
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
  let world = wake_world () in
  let rounds, _ =
    ping_pong ~world ~first:"a" Patchbay_engine.empty_state ~from_call:1
  in
  Alcotest.check names "without earlier progress"
    [ "a wakes b"; "b wakes a"; "a stalls at group:pair" ]
    rounds;
  let with_history =
    counted
      (counted Patchbay_engine.empty_state ~keeper:"a" ~task:"task-a"
         ~content:"a-old")
      ~keeper:"b" ~task:"task-b" ~content:"b-old"
  in
  (* Another run from a fresh state, so a fresh world: the same call ids
     name other wakes here. *)
  let world = wake_world () in
  let rounds, stopped = ping_pong ~world ~first:"a" with_history ~from_call:1 in
  Alcotest.check names "each side with its own earlier progress"
    [ "a wakes b"; "b wakes a"; "a stalls at group:pair" ]
    rounds;
  (* Progress on b's side alone changes what both senders compare: b is
     part of the group either way. *)
  let moved = counted stopped ~keeper:"b" ~task:"task-b" ~content:"b-new" in
  let rounds, _ = ping_pong ~world ~first:"a" moved ~from_call:10 in
  Alcotest.check names "b's progress lets both directions deliver once more"
    [ "a wakes b"; "b wakes a"; "a stalls at group:pair" ]
    rounds

let test_a_queued_call_does_not_hold_back_the_other_sender () =
  let pair = slug "pair" in
  let patch = call_wakes_the_other ~port:"dispatch_one" in
  let world = wake_world () in
  let both_busy = stepper ~world ~rosters:(pair_rosters ~a:busy ~b:busy) patch in
  let st1, fx1 = both_busy Patchbay_engine.empty_state (tool_succeeded ~n:1 ~keeper:"a") in
  Alcotest.check names "a's call waits in the inbox" [] (woke fx1);
  let st2, drained = drain ~world ~group_id:pair ~keeper_name:"a" st1 in
  Alcotest.check names "a cannot take its own call" []
    (woke drained);
  let st3 = counted st2 ~keeper:"b" ~task:"task-b" ~content:"b-work" in
  let a_idle = stepper ~world ~rosters:(pair_rosters ~a:idle ~b:busy) patch in
  let _, fx4 = a_idle st3 (tool_succeeded ~n:2 ~keeper:"b") in
  Alcotest.check names "b's call wakes the idle a" [ "a" ] (woke fx4)

let test_a_broadcast_wake_does_not_hold_back_the_woken_sender () =
  let patch = call_wakes_the_other ~port:"broadcast" in
  let step =
    stepper ~world:(wake_world ()) ~rosters:(pair_rosters ~a:idle ~b:busy) patch
  in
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
let close_in_turn ~world st0 ~from_close =
  let step = stepper ~world two_cable_loop in
  let rec go st n closer rounds =
    if n > from_close + 6 then
      (List.rev ("still running" :: rounds), st)
    else
      let st', fx = step st (turn_closed ~n ~keeper:closer) in
      match woke fx with
      | [ next ] ->
          go (started world st' next) (n + 1) next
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
  let world = wake_world () in
  let rounds, stopped =
    close_in_turn ~world Patchbay_engine.empty_state ~from_close:1
  in
  Alcotest.check names "without progress"
    [ "a wakes b"; "b wakes a"; "a stalls at keeper:b" ]
    rounds;
  let moved = counted stopped ~keeper:"a" ~task:"task-a" ~content:"a-work" in
  let rounds, _ = close_in_turn ~world moved ~from_close:10 in
  Alcotest.check names "a's progress alone opens both cables once"
    [ "a wakes b"; "b wakes a"; "a stalls at keeper:b" ]
    rounds

(* --- Which slot each decision is written to ---

   The laws are extracted, so this does not test a decision. It tests where
   the engine writes one: each step names the decision expected for each
   (cable, subject, sender) it reaches, the expected slots are those
   decisions folded through Patchbay_wake_laws.hold_update_of and
   pending_after, and after every step the engine's slots must equal them,
   with no slot missing and none extra. A held value is compared by whether
   it changed: Store_new_value must change it, the other updates must not.
   A sent wake stays written until the next decision on its slot. Whether it
   still waits then is read from the world, as the engine reads it. *)

type awaiting =
  | Turn of string list  (** keepers, in name order *)
  | Inbox of string * string  (** group, envelope of the queued item *)

type slot_key = string * string * string option  (** cable, subject, actor *)

type judgment = {
  key : slot_key;
  wake : Patchbay_wake_laws.wake_mode;
  decision : Patchbay_wake_laws.decision;
  waits_on : awaiting option;  (** What a wake the decision sends waits on. *)
}

type step =
  | Arrive of Patchbay_signal.trigger_envelope * judgment list
  | Turn_starts of string
  | Progress of string * string * string  (** keeper, task, content *)
  | Drain of { group : string; member : string; envelope : string }

type slot = { version : int; announced : bool; sent : awaiting option }

let show_actor = function
  | Some actor -> actor
  | None -> "-"

let show_key (cable, subject, actor) =
  Printf.sprintf "%s/%s/%s" cable subject (show_actor actor)

let show_awaiting = function
  | None -> "none"
  | Some (Turn keepers) -> "turn:" ^ String.concat "+" keepers
  | Some (Inbox (group, envelope)) -> "inbox:" ^ group ^ ":" ^ envelope

let show_slots slots =
  List.map
    (fun (key, s) ->
      Printf.sprintf "%s v%d announced=%b sent=%s" (show_key key) s.version
        s.announced (show_awaiting s.sent))
    slots

let row_key row : slot_key =
  Yojson.Safe.Util.
    ( row |> member "cable_id" |> to_string,
      row |> member "subject_key" |> to_string,
      row |> member "actor" |> to_string_option )

let queued_item st ~group ~matches =
  List.find_opt matches (Patchbay_engine.group_inbox st ~group_id:(slug group))

(* A sent row, and the wakes to Keepers it waits on: what the world is asked
   about, each a Keeper and a wake id. A queued item is named by its
   envelope. *)
let row_awaiting st row =
  let open Yojson.Safe.Util in
  let awaiting = member "awaiting" row in
  match member "kind" awaiting |> to_string with
  | "turn" ->
      let wakes =
        member "wakes" awaiting |> to_list
        |> List.map (fun wake ->
               ( member "keeper" wake |> to_string,
                 member "wake_id" wake |> to_string ))
      in
      (Turn (List.map fst wakes |> List.sort String.compare), Some wakes)
  | "inbox" -> (
      let group = member "group_id" awaiting |> to_string in
      let event_id = member "event_id" awaiting |> to_string in
      match
        queued_item st ~group
          ~matches:(fun (item : Patchbay_engine.group_inbox_item) ->
            String.equal item.envelope.event_id event_id)
      with
      | Some item -> (Inbox (group, item.envelope.event_id), None)
      | None ->
          Alcotest.failf
            "a sent wake waits on %s's item for %s, which is not queued" group
            event_id)
  | other -> Alcotest.failf "unknown awaiting kind %s" other

(* The engine's slots, versioned against [digests], the digest each slot held
   after the previous step, and the wakes each wake to Keepers waits on. *)
let engine_slots st ~digests =
  let state = Patchbay_engine.state_to_yojson st in
  let rows field = Yojson.Safe.Util.(state |> member field |> to_list) in
  let sent = List.map (fun row -> (row_key row, row_awaiting st row)) (rows "sent_wakes") in
  let slots, digests' =
    List.fold_left
      (fun (slots, digests') row ->
        let key = row_key row in
        let digest = Yojson.Safe.Util.(member "digest" row |> to_string) in
        let version =
          match List.assoc_opt key digests with
          | Some (previous, version) ->
              if String.equal previous digest then version else version + 1
          | None -> 1
        in
        ( ( key,
            {
              version;
              announced = Yojson.Safe.Util.(member "announced" row |> to_bool);
              sent = Option.map fst (List.assoc_opt key sent);
            } )
          :: slots,
          (key, (digest, version)) :: digests' ))
      ([], []) (rows "sample_hold_digests")
  in
  List.iter
    (fun (key, _) ->
      if not (List.mem_assoc key slots) then
        Alcotest.failf "a sent wake on %s with no held value" (show_key key))
    sent;
  let turn_wakes =
    List.filter_map
      (fun (key, (_, wakes)) -> Option.map (fun w -> (key, w)) wakes)
      sent
  in
  (List.sort compare slots, digests', turn_wakes)

(* Whether a written wake still waits, from what the engine is told: a
   queued item waits while it is queued, and a wake sent to Keepers waits
   while none of their turns took it and one of them still may. *)
let still_waits ~world st ~wakes = function
  | Inbox (group, event) ->
      Option.is_some
        (queued_item st ~group
           ~matches:(fun (item : Patchbay_engine.group_inbox_item) ->
             String.equal item.envelope.event_id event))
  | Turn _ -> (
      match wakes with
      | None -> Alcotest.fail "a wake to Keepers without its wake ids"
      | Some wakes ->
          let fates =
            List.map
              (fun (keeper_name, wake_id) ->
                world_fates world ~keeper_name ~wake_id)
              wakes
          in
          (not (List.mem Patchbay_wake_guard.Wake_taken fates))
          && List.mem Patchbay_wake_guard.Wake_waits fates)

let judged ~world ~turn_wakes st slots (j : judgment) =
  let previous = List.assoc_opt j.key slots in
  let previous_sent = Option.bind previous (fun s -> s.sent) in
  let was_pending =
    match previous_sent with
    | Some awaiting ->
        still_waits ~world st ~wakes:(List.assoc_opt j.key turn_wakes) awaiting
    | None -> false
  in
  let version, announced =
    match (Patchbay_wake_laws.hold_update_of j.decision, previous) with
    | Patchbay_wake_laws.Store_new_value, Some s -> (s.version + 1, false)
    | Patchbay_wake_laws.Store_new_value, None -> (1, false)
    | Patchbay_wake_laws.Keep_hold, Some s -> (s.version, s.announced)
    | Patchbay_wake_laws.Mark_announced, Some s -> (s.version, true)
    | (Patchbay_wake_laws.Keep_hold | Patchbay_wake_laws.Mark_announced), None ->
        Alcotest.failf "%s: a decision that keeps a hold on a slot with none"
          (show_key j.key)
  in
  let sent =
    if
      not
        (Patchbay_wake_laws.pending_after j.wake Patchbay_wake_laws.Turn_bearing
           j.decision was_pending)
    then None
    else if was_pending then previous_sent
    else
      match j.waits_on with
      | Some _ as waits_on -> waits_on
      | None -> Alcotest.failf "%s: a sent wake that waits on nothing" (show_key j.key)
  in
  (j.key, { version; announced; sent }) :: List.remove_assoc j.key slots
  |> List.sort compare

(* [st] and the world are as they were before [step]. *)
let expected_after ~world ~turn_wakes st slots = function
  | Arrive (_, judgments) ->
      List.fold_left (judged ~world ~turn_wakes st) slots judgments
  | Turn_starts _ | Progress _ -> slots
  | Drain { group; member; envelope } ->
      List.map
        (fun (key, s) ->
          match s.sent with
          | Some (Inbox (g, e)) when String.equal g group && String.equal e envelope ->
              (key, { s with sent = Some (Turn [ member ]) })
          | Some (Turn _ | Inbox _) | None -> (key, s))
        slots

let run_engine ~world ~rosters patch st = function
  | Arrive (env, _) -> fst (stepper ~world ~rosters patch st env)
  | Turn_starts keeper -> started world st keeper
  | Progress (keeper, task, content) -> counted st ~keeper ~task ~content
  | Drain { group; member; envelope = _ } ->
      fst (drain ~world ~rosters ~group_id:(slug group) ~keeper_name:member st)

let trace ~label ?(rosters = []) patch steps =
  let world = wake_world () in
  ignore
    (List.fold_left
       (fun (n, st, expected, digests, turn_wakes) step ->
         let expected' = expected_after ~world ~turn_wakes st expected step in
         let st' = run_engine ~world ~rosters patch st step in
         let actual, digests', turn_wakes' = engine_slots st' ~digests in
         Alcotest.check names
           (Printf.sprintf "%s, step %d" label n)
           (show_slots expected') (show_slots actual);
         (n + 1, st', expected', digests', turn_wakes'))
       (1, Patchbay_engine.empty_state, [], [], [])
       steps)

let judge ?waits_on ?(wake = Patchbay_wake_laws.Wake_now) key decision =
  { key; wake; decision; waits_on }

let deliver ?wake key waits_on =
  judge ?wake ~waits_on key Patchbay_wake_laws.Deliver

let tool_loop =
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

let join_loop =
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

let one_way =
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

let to_reviewers =
  parse_patch ~id:"to-reviewers"
    {|
[patch]
name = "To reviewers"

[[cables]]
id = "tool-to-reviewers"
from = "tool:masc_tasks.out.succeeded"
to = "group:reviewers.in.dispatch_one"
wake = "now"
|}

let test_each_decision_lands_in_its_own_slot () =
  let open Patchbay_wake_laws in
  let tool_k = ("tool-to-k", "masc_tasks", Some "k") in
  let call n = tool_succeeded ~n ~keeper:"k" in
  trace ~label:"tool loop" tool_loop
    [
      Arrive (call 1, [ deliver tool_k (Turn [ "k" ]) ]);
      Turn_starts "k";
      Arrive (call 2, [ judge tool_k Block_announce ]);
      Turn_starts "k";
      Arrive (call 3, [ judge tool_k Block_quiet ]);
      Progress ("k", "task-1", "rev-a");
      Arrive (call 4, [ deliver tool_k (Turn [ "k" ]) ]);
      Arrive (call 5, [ judge tool_k Coalesce ]);
      Turn_starts "k";
      Arrive (call 6, [ judge tool_k Block_announce ]);
    ];
  let pair_c = ("pair-fire", "c", Some "c") in
  let close n = turn_closed ~n ~keeper:"c" in
  trace ~label:"RFC Join example" join_loop
    [
      Arrive (close 1, [ deliver pair_c (Turn [ "c" ]) ]);
      Turn_starts "c";
      Arrive (close 2, [ judge pair_c Block_announce ]);
      Turn_starts "c";
      Arrive (close 3, [ judge pair_c Block_quiet ]);
      Progress ("c", "task-9", "rev-1");
      Arrive (close 4, [ deliver pair_c (Turn [ "c" ]) ]);
    ];
  let a_b = ("a-wakes-b", "a", Some "a") and b_a = ("b-wakes-a", "b", Some "b") in
  trace ~label:"empty turns over two cables" two_cable_loop
    [
      Arrive (turn_closed ~n:1 ~keeper:"a", [ deliver a_b (Turn [ "b" ]) ]);
      Turn_starts "b";
      Arrive (turn_closed ~n:2 ~keeper:"b", [ deliver b_a (Turn [ "a" ]) ]);
      Turn_starts "a";
      Arrive (turn_closed ~n:3 ~keeper:"a", [ judge a_b Block_announce ]);
      Arrive (turn_closed ~n:4 ~keeper:"b", [ judge b_a Block_announce ]);
      Progress ("a", "task-a", "a-work");
      Arrive (turn_closed ~n:5 ~keeper:"a", [ deliver a_b (Turn [ "b" ]) ]);
      Arrive (turn_closed ~n:6 ~keeper:"b", [ deliver b_a (Turn [ "a" ]) ]);
    ];
  let a_to_b = ("a-to-b", "a", Some "a") in
  trace ~label:"the target's own progress" one_way
    [
      Arrive (turn_closed ~n:1 ~keeper:"a", [ deliver a_to_b (Turn [ "b" ]) ]);
      Turn_starts "b";
      Arrive (turn_closed ~n:2 ~keeper:"a", [ judge a_to_b Block_announce ]);
      Progress ("b", "task-b", "b-work");
      Arrive (turn_closed ~n:3 ~keeper:"a", [ deliver a_to_b (Turn [ "b" ]) ]);
    ];
  let reviewers =
    [
      {
        Patchbay_engine.group_id = slug "reviewers";
        members = [ ("r1", busy); ("r2", busy) ];
        reading = Patchbay_engine.Every_member_read;
      };
    ]
  in
  let k_calls = ("tool-to-reviewers", "masc_tasks", Some "k") in
  trace ~label:"an item, then the member who drains it" ~rosters:reviewers
    to_reviewers
    [
      Arrive (call 1, [ deliver k_calls (Inbox ("reviewers", "tool-1")) ]);
      Progress ("k", "task-1", "rev-a");
      Arrive (call 2, [ judge k_calls Coalesce ]);
      Drain { group = "reviewers"; member = "r1"; envelope = "tool-1" };
      Arrive (call 3, [ judge k_calls Coalesce ]);
      Turn_starts "r1";
      Arrive (call 4, [ deliver k_calls (Inbox ("reviewers", "tool-4")) ]);
    ]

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
      ( "slot trace",
        [
          Alcotest.test_case "each decision lands in its own slot" `Quick
            test_each_decision_lands_in_its_own_slot;
        ] );
    ]

(* The office scenarios under fixtures/patchbay_scenarios, run through the
   routing engine.

   test_patchbay_example_patches reads each scenario with the server's parser
   and follows its cables on paper. This test sends the envelopes the producers
   ring into [Patchbay_engine.step_trigger], with a roster for every group, and
   reads which Keeper each step wakes and through which cable. A cable that no
   step in a scenario's walk rings fails the walk.

   What it does not cover: the host. The rosters stay as written for the whole
   walk, so a woken member never turns busy. A woken Keeper's turn takes its
   wake before the next step, and records no progress. The host's merging of
   wakes in a tick, and what a woken Keeper does, are outside the engine. *)

module Toml = Patchbay_toml
module FC = Patchbay_first_class
module S = Patchbay_signal
module P = Patchbay_producer
module E = Patchbay_engine

let scenarios_dir = "fixtures/patchbay_scenarios"

let slug raw =
  match FC.validate_slug raw with
  | Ok slug -> slug
  | Error reason -> Alcotest.fail reason

let read_file path = In_channel.with_open_bin path In_channel.input_all

(* A scenario ships turned off. A person names the groups and turns it on; here
   the group names stay and the patch is turned on. *)
let load name =
  let id = Filename.remove_extension name in
  match Toml.parse_toml ~id (read_file (Filename.concat scenarios_dir name)) with
  | Ok doc -> { doc with Toml.enabled = true }
  | Error error ->
      Alcotest.failf "%s does not parse: %s" name
        (Toml.parse_error_to_string error)

let roster group_id members : E.group_roster =
  { group_id = slug group_id; members; reading = E.Every_member_read }

let idle name = (name, E.Member_idle)
let busy name = (name, E.Member_busy)

let next_event_id =
  let counter = ref 0 in
  fun prefix ->
    incr counter;
    Printf.sprintf "%s-%d" prefix !counter

(* [actor] moves [task] into verification. [digest] stands for what the move
   changed: the same digest on the same task is the same work again. *)
let submitted ~actor ~task ~digest =
  P.Task_moved
    {
      event_id = next_event_id "ev-submitted";
      task_id = task;
      move = P.Submitted;
      revision_digest = digest;
      actor = Some actor;
    }

(* The verifier judges the work [producer] submitted. Each submission gets its
   own [verification]. *)
let verdict ~producer ~task ~verification judgment =
  P.Verdict_given
    {
      event_id = next_event_id "ev-verdict";
      task_id = task;
      verification_id = verification;
      verdict = judgment;
      producer = Some producer;
      actor = Some "verifier-run";
    }

let envelope_of event =
  match P.envelope event with
  | Ok envelope -> envelope
  | Error detail -> Alcotest.failf "the producer refused the event: %s" detail

(* The engine state and the wakes earlier steps sent. *)
type world = {
  engine : E.state;
  sent : (string * string) list;  (** Keeper and wake id. *)
}

let start = { engine = E.empty_state; sent = [] }

(* Every Keeper an earlier step woke has run its turn before the next
   envelope comes: a wake an earlier step sent was taken. Any other wake was
   never sent, the ones this step sends included, such as the wake a cable
   from [out.stalled] sends for a stall the step raises. *)
let taken_before world : Patchbay_wake_guard.wake_fates =
 fun ~keeper_name ~wake_id ->
  if List.mem (keeper_name, wake_id) world.sent then
    Patchbay_wake_guard.Wake_taken
  else Patchbay_wake_guard.Wake_never_sent

let after world engine effects =
  {
    engine;
    sent =
      List.filter_map
        (function
          | E.Wake_keeper wake -> Some (wake.keeper_name, wake.wake_id)
          | E.Enqueued_group_inbox _ | E.Announce_stall _
          | E.Emit_derived_trigger _ | E.Quorum_understaffed _
          | E.Trigger_addon_refresh _ | E.Trigger_addon_act _
          | E.Trigger_fusion_deliberate _ ->
              None)
        effects
      @ world.sent;
  }

let step doc ~rosters world event =
  let engine, effects =
    E.step_trigger ~patches:[ doc ]
      ~eval_gate:(fun (_ : S.gate_condition) -> true)
      ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      ~wakes:(taken_before world) world.engine (envelope_of event)
  in
  (after world engine effects, effects)

let sources ((first : E.cable_source), rest) = first :: rest

(* One line for each cable of an effect: a wake or an item names every cable
   that made it. *)
let describe = function
  | E.Wake_keeper { keeper_name; wake; sources = cables; _ } ->
      List.map
        (fun (cable : E.cable_source) ->
          Printf.sprintf "wake %s via %s (%s)" keeper_name cable.cable_id
            (FC.wake_mode_to_string wake))
        (sources cables)
  | E.Enqueued_group_inbox item ->
      List.map
        (fun (cable : E.cable_source) ->
          Printf.sprintf "queue %s via %s"
            (FC.slug_to_string item.E.group_id)
            cable.cable_id)
        (sources item.E.sources)
  | E.Announce_stall { envelope; stalled = _ } ->
      [ Printf.sprintf "stall from %s" (FC.module_addr_to_string envelope.S.source) ]
  | E.Emit_derived_trigger _ ->
      Alcotest.fail "a scenario has no Join to release"
  | E.Quorum_understaffed _ | E.Trigger_addon_refresh _
  | E.Trigger_addon_act _ | E.Trigger_fusion_deliberate _ ->
      Alcotest.fail "a scenario only wakes Keepers"

let cables_of = function
  | E.Wake_keeper { sources = cables; _ } ->
      List.map (fun (cable : E.cable_source) -> cable.cable_id) (sources cables)
  | E.Enqueued_group_inbox item ->
      List.map
        (fun (cable : E.cable_source) -> cable.cable_id)
        (sources item.E.sources)
  | E.Announce_stall _ | E.Emit_derived_trigger _ | E.Quorum_understaffed _
  | E.Trigger_addon_refresh _ | E.Trigger_addon_act _
  | E.Trigger_fusion_deliberate _ ->
      []

let sorted = List.sort String.compare

let check_effects label expected effects =
  Alcotest.(check (list string))
    label (sorted expected)
    (sorted (List.concat_map describe effects))

(* One step's effects, read as text. *)
let effects_of doc ~rosters world event =
  let world, effects = step doc ~rosters world event in
  (world, List.concat_map describe effects)

(* Runs [steps] in order against one world, checks what each one does, and
   returns every cable a step rang. *)
let walk doc ~rosters steps =
  let _, rung =
    List.fold_left
      (fun (world, rung) (label, event, expected) ->
        let world, effects = step doc ~rosters world event in
        check_effects label expected effects;
        (world, List.concat_map cables_of effects @ rung))
      (start, []) steps
  in
  rung

let check_every_cable_rang doc rung =
  List.iter
    (fun (cable : S.cable) ->
      Alcotest.(check bool)
        (cable.id ^ " rings somewhere in the walk")
        true (List.mem cable.id rung))
    doc.Toml.cables

(* 01 civil complaint. *)

let complaint = "01-civil-complaint.toml"

let complaint_rosters =
  [
    roster "complaint-inbox" [ idle "ci1" ];
    roster "intake-desk" [ idle "in1"; busy "in2" ];
    roster "dept-handlers" [ idle "dh1"; busy "dh2" ];
    roster "reply-desk" [ idle "rp1" ];
    roster "duty-leads" [ idle "dl1" ];
  ]

let test_complaint_walk () =
  let doc = load complaint in
  let rung =
    walk doc ~rosters:complaint_rosters
      [
        ( "the inbox files a complaint",
          submitted ~actor:"ci1" ~task:"c-1" ~digest:"d1",
          [ "wake in1 via c-file (now)" ] );
        ( "the intake desk hands it to a department",
          submitted ~actor:"in1" ~task:"c-1-intake" ~digest:"d2",
          [ "wake dh1 via c-assign (now)" ] );
        ( "the intake desk hands the same complaint over again, unchanged",
          submitted ~actor:"in1" ~task:"c-1-intake" ~digest:"d2",
          [ "stall from group:dept-handlers"; "wake dl1 via c-repeat-escalates (now)" ]
        );
        ( "the department's reply is approved",
          verdict ~producer:"dh1" ~task:"c-1-reply" ~verification:"vrf-1"
            S.Verdict_approved,
          [ "wake rp1 via c-reply-approved (now)" ] );
      ]
  in
  check_every_cable_rang doc rung

(* The group that submits has to be the one the Keeper is in. *)
let test_complaint_a_submission_from_outside_the_group_rings_nothing () =
  let doc = load complaint in
  let _, effects =
    effects_of doc ~rosters:complaint_rosters start
      (submitted ~actor:"outsider" ~task:"c-1" ~digest:"d1")
  in
  Alcotest.(check (list string)) "rings" [] effects

(* The reply desk is woken once for one approval. The same event replayed
   is held back quietly. The same approval under a new event is the same
   value again: the stall rises where the delivery was held back, at the
   reply desk, which has no stalled cable. *)
let test_complaint_an_approval_delivered_twice_wakes_the_reply_desk_once () =
  let doc = load complaint in
  let approval () =
    verdict ~producer:"dh1" ~task:"c-1-reply" ~verification:"vrf-1" S.Verdict_approved
  in
  let first_event = approval () in
  let world, first =
    effects_of doc ~rosters:complaint_rosters start first_event
  in
  let world, replayed =
    effects_of doc ~rosters:complaint_rosters world first_event
  in
  let _, again = effects_of doc ~rosters:complaint_rosters world (approval ()) in
  Alcotest.(check (list string))
    "first" [ "wake rp1 via c-reply-approved (now)" ] first;
  Alcotest.(check (list string)) "replayed" [] replayed;
  Alcotest.(check (list string))
    "again" [ "stall from group:reply-desk" ] again

(* A rejection already goes back to the Keeper that submitted, through
   lib/completion_authority_wakeup.mli. The patch has no cable for it. *)
let test_complaint_rejection_rings_nothing () =
  let doc = load complaint in
  let _, effects =
    effects_of doc ~rosters:complaint_rosters start
      (verdict ~producer:"dh1" ~task:"c-1-reply" ~verification:"vrf-1"
         S.Verdict_rejected)
  in
  Alcotest.(check (list string)) "rings" [] effects

let test_complaint_verdict_on_another_groups_task_rings_nothing () =
  let doc = load complaint in
  let _, effects =
    effects_of doc ~rosters:complaint_rosters start
      (verdict ~producer:"outsider" ~task:"c-1" ~verification:"vrf-1"
         S.Verdict_approved)
  in
  Alcotest.(check (list string)) "rings" [] effects

(* The digest of a verdict names its verification, so an approval that names a
   new verification is not a repeat. The server takes one approval per task, so
   this checks the digest rule, not a sequence the server produces. *)
let test_complaint_a_redone_approval_is_not_a_repeat () =
  let doc = load complaint in
  let world, first =
    effects_of doc ~rosters:complaint_rosters start
      (verdict ~producer:"dh1" ~task:"c-1-reply" ~verification:"vrf-1"
         S.Verdict_approved)
  in
  let _, second =
    effects_of doc ~rosters:complaint_rosters world
      (verdict ~producer:"dh1" ~task:"c-1-reply" ~verification:"vrf-2"
         S.Verdict_approved)
  in
  Alcotest.(check (list string))
    "first" [ "wake rp1 via c-reply-approved (now)" ] first;
  Alcotest.(check (list string))
    "second" [ "wake rp1 via c-reply-approved (now)" ] second

(* [dispatch_one] hands the work to the idle members in turn, and the turn is
   kept in the engine state. *)
let test_complaint_idle_members_are_woken_in_turn () =
  let doc = load complaint in
  let rosters =
    [
      roster "intake-desk" [ idle "in1" ];
      roster "dept-handlers" [ idle "dh1"; idle "dh2" ];
    ]
  in
  let handoff world task =
    effects_of doc ~rosters world (submitted ~actor:"in1" ~task ~digest:task)
  in
  let world, first = handoff start "c-1" in
  let world, second = handoff world "c-2" in
  let _, third = handoff world "c-3" in
  Alcotest.(check (list string))
    "first" [ "wake dh1 via c-assign (now)" ] first;
  Alcotest.(check (list string))
    "second" [ "wake dh2 via c-assign (now)" ] second;
  Alcotest.(check (list string))
    "third" [ "wake dh1 via c-assign (now)" ] third

(* The cables of a scenario leave [exclude_actor] off. A Keeper that sits in both
   the group that hands over and the group that receives is then woken for the
   work it handed over itself. A patch that wants the next stage done by someone
   else sets [exclude_actor = true] on that cable. *)
let test_complaint_a_keeper_in_both_groups_is_woken_for_its_own_handoff () =
  let doc = load complaint in
  let rosters =
    [
      roster "intake-desk" [ idle "in1" ];
      roster "dept-handlers" [ idle "in1"; busy "dh2" ];
    ]
  in
  let _, effects =
    effects_of doc ~rosters start
      (submitted ~actor:"in1" ~task:"c-1-intake" ~digest:"d2")
  in
  Alcotest.(check (list string))
    "rings" [ "wake in1 via c-assign (now)" ] effects

let test_complaint_a_busy_group_keeps_the_work_until_a_member_is_idle () =
  let doc = load complaint in
  let rosters =
    [
      roster "intake-desk" [ idle "in1" ];
      roster "dept-handlers" [ busy "dh1"; busy "dh2" ];
    ]
  in
  let handoff = submitted ~actor:"in1" ~task:"c-1-intake" ~digest:"d2" in
  let world, queued = effects_of doc ~rosters start handoff in
  let dept = slug "dept-handlers" in
  Alcotest.(check (list string))
    "queued" [ "queue dept-handlers via c-assign" ] queued;
  Alcotest.(check int)
    "waiting" 1
    (List.length (E.group_inbox world.engine ~group_id:dept));
  let state, woke =
    E.drain_group_on_member_idle ~group_id:dept ~keeper_name:"dh2" ~rosters
      ~wakes:(taken_before world) world.engine
  in
  Alcotest.(check (list string))
    "woken when dh2 turns idle"
    [ "wake dh2 via c-assign (now)" ]
    (List.concat_map describe woke);
  Alcotest.(check int)
    "waiting after" 0
    (List.length (E.group_inbox state ~group_id:dept))

(* 02 approval document. *)

let approval = "02-approval-document.toml"

let approval_rosters =
  [
    roster "drafters" [ idle "dr1" ];
    roster "team-leads" [ idle "tl1" ];
    roster "finance-desk" [ idle "fd1" ];
    roster "legal-desk" [ idle "ld1" ];
    roster "approvers" [ idle "ap1"; busy "ap2" ];
    roster "records-office" [ idle "ro1" ];
    roster "executives" [ idle "ex1" ];
  ]

let test_approval_walk () =
  let doc = load approval in
  let rung =
    walk doc ~rosters:approval_rosters
      [
        ( "a drafter submits the document",
          submitted ~actor:"dr1" ~task:"doc-1" ~digest:"d1",
          [ "wake tl1 via c-draft (now)" ] );
        ( "the drafter submits the same document again, unchanged",
          submitted ~actor:"dr1" ~task:"doc-1" ~digest:"d1",
          [ "stall from group:team-leads"; "wake ex1 via c-repeat-escalates (now)" ]
        );
        ( "the team lead hands it to finance and legal at the same time",
          submitted ~actor:"tl1" ~task:"doc-1-lead" ~digest:"d2",
          [ "wake fd1 via c-ask-finance (now)"; "wake ld1 via c-ask-legal (now)" ]
        );
        ( "finance hands in its review",
          submitted ~actor:"fd1" ~task:"fin-1" ~digest:"d3",
          [ "wake ap1 via c-finance-done (now)" ] );
        ( "legal hands in its review",
          submitted ~actor:"ld1" ~task:"leg-1" ~digest:"d4",
          [ "wake ap1 via c-legal-done (now)" ] );
        ( "the approvers' task is approved",
          verdict ~producer:"ap1" ~task:"doc-1-approve" ~verification:"vrf-1"
            S.Verdict_approved,
          [ "wake ro1 via c-execute (now)" ] );
      ]
  in
  check_every_cable_rang doc rung

let test_approval_an_approval_delivered_twice_wakes_the_records_office_once () =
  let doc = load approval in
  let judged () =
    verdict ~producer:"ap1" ~task:"doc-1-approve" ~verification:"vrf-1" S.Verdict_approved
  in
  let first_event = judged () in
  let world, first =
    effects_of doc ~rosters:approval_rosters start first_event
  in
  let world, replayed =
    effects_of doc ~rosters:approval_rosters world first_event
  in
  let _, again = effects_of doc ~rosters:approval_rosters world (judged ()) in
  Alcotest.(check (list string))
    "first" [ "wake ro1 via c-execute (now)" ] first;
  Alcotest.(check (list string)) "replayed" [] replayed;
  Alcotest.(check (list string))
    "again" [ "stall from group:records-office" ] again

(* Nothing waits for both desks: no join sits between them and the approvers. *)
let test_approval_one_desk_alone_wakes_the_approvers () =
  let doc = load approval in
  let _, effects =
    effects_of doc ~rosters:approval_rosters start
      (submitted ~actor:"fd1" ~task:"fin-1" ~digest:"d3")
  in
  Alcotest.(check (list string))
    "rings" [ "wake ap1 via c-finance-done (now)" ] effects

(* 03 month-end close. *)

let close = "03-month-end-close.toml"

let close_rosters =
  [
    roster "finance-office" [ idle "fo1" ];
    roster "close-leads" [ idle "cl1" ];
    roster "sales-collectors" [ idle "sc1" ];
    roster "cost-collectors" [ idle "cc1" ];
    roster "stock-collectors" [ idle "kc1" ];
    roster "reconcilers" [ idle "rc1"; busy "rc2" ];
    roster "reporters" [ idle "rp1" ];
    roster "cfo-office" [ idle "cf1" ];
  ]

let test_close_walk () =
  let doc = load close in
  let rung =
    walk doc ~rosters:close_rosters
      [
        ( "the finance office opens the close",
          submitted ~actor:"fo1" ~task:"close-1" ~digest:"d1",
          [ "wake cl1 via c-open (now)" ] );
        ( "the finance office opens the same close again, unchanged",
          submitted ~actor:"fo1" ~task:"close-1" ~digest:"d1",
          [ "stall from group:close-leads"; "wake cf1 via c-repeat-escalates (now)" ]
        );
        ( "the close lead asks the three collector groups",
          submitted ~actor:"cl1" ~task:"close-1-lead" ~digest:"d2",
          [
            "wake sc1 via c-ask-sales (now)";
            "wake cc1 via c-ask-cost (now)";
            "wake kc1 via c-ask-stock (now)";
          ] );
        ( "sales hands in",
          submitted ~actor:"sc1" ~task:"sales-1" ~digest:"d3",
          [ "wake rc1 via c-sales-in (at_tick)" ] );
        ( "cost hands in",
          submitted ~actor:"cc1" ~task:"cost-1" ~digest:"d4",
          [ "wake rc1 via c-cost-in (at_tick)" ] );
        ( "stock hands in",
          submitted ~actor:"kc1" ~task:"stock-1" ~digest:"d5",
          [ "wake rc1 via c-stock-in (at_tick)" ] );
        ( "the reconcilers' task is approved",
          verdict ~producer:"rc1" ~task:"close-1-reconcile" ~verification:"vrf-1"
            S.Verdict_approved,
          [ "wake rp1 via c-report (now)" ] );
      ]
  in
  check_every_cable_rang doc rung

let test_close_an_approval_delivered_twice_wakes_the_reporters_once () =
  let doc = load close in
  let judged () =
    verdict ~producer:"rc1" ~task:"close-1-reconcile" ~verification:"vrf-1" S.Verdict_approved
  in
  let first_event = judged () in
  let world, first = effects_of doc ~rosters:close_rosters start first_event in
  let world, replayed =
    effects_of doc ~rosters:close_rosters world first_event
  in
  let _, again = effects_of doc ~rosters:close_rosters world (judged ()) in
  Alcotest.(check (list string)) "first" [ "wake rp1 via c-report (now)" ] first;
  Alcotest.(check (list string)) "replayed" [] replayed;
  Alcotest.(check (list string))
    "again" [ "stall from group:reporters" ] again

(* The engine hands the host one wake for each collector's handoff. It does not
   hold the first two back until the third arrives. *)
let test_close_one_collector_alone_wakes_a_reconciler () =
  let doc = load close in
  let _, effects =
    effects_of doc ~rosters:close_rosters start
      (submitted ~actor:"sc1" ~task:"sales-1" ~digest:"d3")
  in
  Alcotest.(check (list string))
    "rings" [ "wake rc1 via c-sales-in (at_tick)" ] effects

let () =
  Alcotest.run "Patchbay_scenarios_walk"
    [
      ( "01 civil complaint",
        [
          Alcotest.test_case "every cable rings in the walk" `Quick
            test_complaint_walk;
          Alcotest.test_case "a rejection rings nothing through the patch"
            `Quick test_complaint_rejection_rings_nothing;
          Alcotest.test_case "a verdict on another group's task rings nothing"
            `Quick test_complaint_verdict_on_another_groups_task_rings_nothing;
          Alcotest.test_case "a redone approval is not a repeat" `Quick
            test_complaint_a_redone_approval_is_not_a_repeat;
          Alcotest.test_case "a submission from outside the group rings nothing"
            `Quick test_complaint_a_submission_from_outside_the_group_rings_nothing;
          Alcotest.test_case
            "an approval delivered twice wakes the reply desk once" `Quick
            test_complaint_an_approval_delivered_twice_wakes_the_reply_desk_once;
          Alcotest.test_case "idle members are woken in turn" `Quick
            test_complaint_idle_members_are_woken_in_turn;
          Alcotest.test_case
            "a Keeper in both groups is woken for its own handoff" `Quick
            test_complaint_a_keeper_in_both_groups_is_woken_for_its_own_handoff;
          Alcotest.test_case
            "a busy group keeps the work until a member is idle" `Quick
            test_complaint_a_busy_group_keeps_the_work_until_a_member_is_idle;
        ] );
      ( "02 approval document",
        [
          Alcotest.test_case "every cable rings in the walk" `Quick
            test_approval_walk;
          Alcotest.test_case "one desk alone wakes the approvers" `Quick
            test_approval_one_desk_alone_wakes_the_approvers;
          Alcotest.test_case
            "an approval delivered twice wakes the records office once" `Quick
            test_approval_an_approval_delivered_twice_wakes_the_records_office_once;
        ] );
      ( "03 month-end close",
        [
          Alcotest.test_case "every cable rings in the walk" `Quick
            test_close_walk;
          Alcotest.test_case "one collector alone wakes a reconciler" `Quick
            test_close_one_collector_alone_wakes_a_reconciler;
          Alcotest.test_case
            "an approval delivered twice wakes the reporters once" `Quick
            test_close_an_approval_delivered_twice_wakes_the_reporters_once;
        ] );
    ]

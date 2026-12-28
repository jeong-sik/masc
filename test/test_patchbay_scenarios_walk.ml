(* The office scenarios under fixtures/patchbay_scenarios, run through the
   routing engine.

   test_patchbay_example_patches reads each scenario with the server's parser
   and follows its cables on paper. This test sends the envelopes the producers
   ring into [Patchbay_engine.step_trigger], with a roster for every group, and
   reads which Keeper each step wakes and through which cable. A cable that no
   step in a scenario's walk rings fails the walk.

   What it does not cover: the host. The rosters stay as written for the whole
   walk, so a woken member never turns busy. The host's merging of wakes in a
   tick, and what a woken Keeper does, are outside the engine. *)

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
  { group_id = slug group_id; members }

let idle name = (name, E.Member_idle)
let busy name = (name, E.Member_busy)

let next_event_id =
  let counter = ref 0 in
  fun prefix ->
    incr counter;
    Printf.sprintf "%s-%d" prefix !counter

(* [actor] moves [task] into verification. [digest] stands for what the move
   changed. *)
let submitted ~actor ~task ~digest =
  P.Task_moved
    {
      event_id = next_event_id "ev-submitted";
      task_id = task;
      move = P.Submitted None;
      goals = P.Goals_linked [];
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
      flaw_progress = None;
      goals = P.Goals_linked [];
      producer = Some producer;
      actor = Some "verifier-run";
    }

(* [keeper]'s run of [group]'s check ends. Whether a failure shrank is already
   worked out in [ending]: test_keeper_check_run works it out from the record
   and takes such a run of failures through a patch. *)
let checked ~group ~keeper ~task ending =
  let run_id = next_event_id "run" in
  P.Check_finished
    {
      finish =
        {
          run_id;
          group = slug group;
          check = slug "page";
          keeper_name = keeper;
          task_id = task;
          ending;
          revision_digest = "digest-" ^ run_id;
        };
      goals = P.Goals_linked [];
    }

let step doc ~rosters event =
  E.step_trigger ~patches:[ doc ]
    ~rosters
    ~owner_of_subject:(fun ~subject_key:_ -> None)
    ~eval_gate:(fun ~assuming:_ (_ : S.gate_condition) -> E.Gate_opens)
    (P.envelope event)

let describe = function
  | E.Wake_keeper
      { keeper_name
      ; wake
      ; cable_id
      ; ends = _
      ; envelope = _
      ; patch_id = _
      ; also_via = _
      ; operator_authority = _
      } ->
      Printf.sprintf "wake %s via %s (%s)" keeper_name cable_id
        (FC.wake_mode_to_string wake)
  | E.Withheld_from_keeper _ | E.Withheld_goal_links_unread _
  | E.Withheld_delivery_unread _ | E.Withheld_no_member _
  | E.Withheld_loop _
  | E.Withheld_quorum_short _ | E.Withheld_gate_unread _ | E.Withheld_gate_shut _ | E.Passed_on _
  | E.Trigger_addon_refresh _
  | E.Trigger_addon_act _ | E.Trigger_fusion_deliberate _ | E.Trigger_patch_walk _ ->
      Alcotest.fail "a scenario only wakes Keepers"

let cable_of = function
  | E.Wake_keeper { cable_id; _ } -> Some cable_id
  | E.Withheld_from_keeper _ | E.Withheld_goal_links_unread _
  | E.Withheld_delivery_unread _ | E.Withheld_no_member _
  | E.Withheld_loop _
  | E.Withheld_quorum_short _ | E.Withheld_gate_unread _ | E.Withheld_gate_shut _ | E.Passed_on _
  | E.Trigger_addon_refresh _
  | E.Trigger_addon_act _ | E.Trigger_fusion_deliberate _ | E.Trigger_patch_walk _ ->
      None

let sorted = List.sort String.compare

let check_effects label expected effects =
  Alcotest.(check (list string))
    label (sorted expected)
    (sorted (List.map describe effects))

(* One step's effects, read as text. *)
let effects_of doc ~rosters event =
  List.map describe (step doc ~rosters event)

(* Runs [steps] in order, checks what each one does, and returns every cable a
   step rang. *)
let walk doc ~rosters steps =
  List.fold_left
    (fun rung (label, event, expected) ->
      let effects = step doc ~rosters event in
      check_effects label expected effects;
      List.filter_map cable_of effects @ rung)
    [] steps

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
  let effects =
    effects_of doc ~rosters:complaint_rosters
      (submitted ~actor:"outsider" ~task:"c-1" ~digest:"d1")
  in
  Alcotest.(check (list string)) "rings" [] effects

(* A rejection already goes back to the Keeper that submitted, through
   lib/completion_authority_wakeup.mli. The patch has no cable for it. *)
let test_complaint_rejection_rings_nothing () =
  let doc = load complaint in
  let effects =
    effects_of doc ~rosters:complaint_rosters
      (verdict ~producer:"dh1" ~task:"c-1-reply" ~verification:"vrf-1"
         S.Verdict_rejected)
  in
  Alcotest.(check (list string)) "rings" [] effects

let test_complaint_verdict_on_another_groups_task_rings_nothing () =
  let doc = load complaint in
  let effects =
    effects_of doc ~rosters:complaint_rosters
      (verdict ~producer:"outsider" ~task:"c-1" ~verification:"vrf-1"
         S.Verdict_approved)
  in
  Alcotest.(check (list string)) "rings" [] effects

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
  let effects =
    effects_of doc ~rosters
      (submitted ~actor:"in1" ~task:"c-1-intake" ~digest:"d2")
  in
  Alcotest.(check (list string))
    "rings" [ "wake in1 via c-assign (now)" ] effects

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
  ]

let test_approval_walk () =
  let doc = load approval in
  let rung =
    walk doc ~rosters:approval_rosters
      [
        ( "a drafter submits the document",
          submitted ~actor:"dr1" ~task:"doc-1" ~digest:"d1",
          [ "wake tl1 via c-draft (now)" ] );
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

(* Nothing waits for both desks: one desk's work wakes the approvers. *)
let test_approval_one_desk_alone_wakes_the_approvers () =
  let doc = load approval in
  let effects =
    effects_of doc ~rosters:approval_rosters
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
  ]

let test_close_walk () =
  let doc = load close in
  let rung =
    walk doc ~rosters:close_rosters
      [
        ( "the finance office opens the close",
          submitted ~actor:"fo1" ~task:"close-1" ~digest:"d1",
          [ "wake cl1 via c-open (now)" ] );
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

(* The engine hands the host one wake for each collector's handoff. It does not
   hold the first two back until the third arrives. *)
let test_close_one_collector_alone_wakes_a_reconciler () =
  let doc = load close in
  let effects =
    effects_of doc ~rosters:close_rosters
      (submitted ~actor:"sc1" ~task:"sales-1" ~digest:"d3")
  in
  Alcotest.(check (list string))
    "rings" [ "wake rc1 via c-sales-in (at_tick)" ] effects

(* 04 notice page. *)

let notice = "04-notice-page-check.toml"

let notice_rosters =
  [
    roster "notice-writers" [ idle "nw1" ];
    roster "proofreaders" [ idle "pr1"; busy "pr2" ];
    roster "desk-leads" [ idle "dl1" ];
    roster "publishers" [ idle "pb1" ];
  ]

let failed step rest : Keeper_check_ending.failed_steps =
  Failure_progress_laws.Items (step, rest)

(* The writer is told how each run ended by masc itself, so a failure the
   writer can still mend rings no cable here. *)
let test_notice_walk () =
  let doc = load notice in
  let checked = checked ~group:"notice-writers" ~keeper:"nw1" ~task:"n-1" in
  let render = failed "render" [] in
  let rung =
    walk doc ~rosters:notice_rosters
      [
        ( "the page fails at three steps",
          checked
            (Judged
               (Failed
                  {
                    steps = failed "schema" [ "render"; "links" ];
                    progress = First;
                  })),
          [] );
        ( "then at two of them",
          checked
            (Judged
               (Failed
                  { steps = failed "schema" [ "render" ]; progress = Shrunk })),
          [] );
        ( "then at one",
          checked (Judged (Failed { steps = render; progress = Shrunk })),
          [] );
        ( "and at the same one again",
          checked
            (Judged (Stopped (Not_shrinking { previous = render; current = render }))),
          [ "wake dl1 via c-stopped (now)" ] );
        ( "the check says fixing will not help",
          checked (Judged (Stopped (By_check "key in page"))),
          [ "wake dl1 via c-stopped (now)" ] );
        ( "a failure when the record did not read",
          checked (Judged (Failed { steps = render; progress = Unread })),
          [] );
        ( "the check prints no verdict",
          checked (Not_judged "the last line is not JSON"),
          [ "wake dl1 via c-no-verdict (now)" ] );
        ( "the check runs past its limit",
          checked (Timed_out { limit_sec = 120 }),
          [ "wake dl1 via c-no-verdict (now)" ] );
        ( "the page passes",
          checked (Judged Passed),
          [ "wake pr1 via c-checked (now)" ] );
        ( "the proofreaders' task is approved",
          verdict ~producer:"pr1" ~task:"n-1-proof" ~verification:"vrf-1"
            S.Verdict_approved,
          [ "wake pb1 via c-publish (now)" ] );
      ]
  in
  check_every_cable_rang doc rung

(* A check belongs to the group that defines it. The same Keeper may run
   another group's check after it moves there. *)
let test_notice_a_check_of_another_group_rings_nothing () =
  let doc = load notice in
  let effects =
    effects_of doc ~rosters:notice_rosters
      (checked ~group:"other-writers" ~keeper:"nw1" ~task:"n-1" (Judged Passed))
  in
  Alcotest.(check (list string)) "rings" [] effects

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
          Alcotest.test_case "a submission from outside the group rings nothing"
            `Quick test_complaint_a_submission_from_outside_the_group_rings_nothing;
          Alcotest.test_case
            "a Keeper in both groups is woken for its own handoff" `Quick
            test_complaint_a_keeper_in_both_groups_is_woken_for_its_own_handoff;
        ] );
      ( "02 approval document",
        [
          Alcotest.test_case "every cable rings in the walk" `Quick
            test_approval_walk;
          Alcotest.test_case "one desk alone wakes the approvers" `Quick
            test_approval_one_desk_alone_wakes_the_approvers;
        ] );
      ( "03 month-end close",
        [
          Alcotest.test_case "every cable rings in the walk" `Quick
            test_close_walk;
          Alcotest.test_case "one collector alone wakes a reconciler" `Quick
            test_close_one_collector_alone_wakes_a_reconciler;
        ] );
      ( "04 notice page",
        [
          Alcotest.test_case "every cable rings in the walk" `Quick
            test_notice_walk;
          Alcotest.test_case "a check of another group rings nothing" `Quick
            test_notice_a_check_of_another_group_rings_nothing;
        ] );
    ]

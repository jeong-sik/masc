(** The production templates that carry desks
    ([docs/rfc/RFC-a-production-template-brings-qualified-desks-and-typed-checks.md]
    §3, layer 7), walked through the routing engine as they ship: which desk
    each step wakes and through which cable, and that every cable rings
    somewhere in the walk. test_patchbay_templates reads, saves and offers
    every shipped template; this file follows one request through each. *)

module FC = Patchbay_first_class
module S = Patchbay_signal
module P = Patchbay_producer
module E = Patchbay_engine

let slug raw =
  match FC.validate_slug raw with
  | Ok slug -> slug
  | Error reason -> Alcotest.fail reason

(* A template ships turned off. A person seats Keepers and turns it on; here
   the desk names stay. *)
let template id =
  match
    List.find_opt
      (fun (t : Masc.Patchbay_templates.template) ->
        String.equal t.patch.id id)
      (Masc.Patchbay_templates.shipped ()).templates
  with
  | Some t -> { t.patch with Patchbay_toml.enabled = true }
  | None -> Alcotest.failf "%s is not shipped" id

(* One idle Keeper at each desk. *)
let roster group keeper : E.group_roster =
  { group_id = slug group; members = [ (keeper, E.Member_idle) ] }

(* The Keepers [event] wakes, each with its cable. A desk template only wakes
   Keepers. *)
let wakes doc ~rosters event =
  E.step_trigger ~patches:[ doc ] ~rosters
    ~owner_of_subject:(fun ~subject_key:_ -> None)
    ~eval_gate:(fun ~assuming:_ (_ : S.gate_condition) -> E.Gate_opens)
    (P.envelope event)
  |> List.map (function
       | E.Wake_keeper { keeper_name; cable_id; _ } -> (keeper_name, cable_id)
       | E.Withheld_from_keeper _ | E.Withheld_goal_links_unread _
       | E.Withheld_delivery_unread _ | E.Withheld_no_member _
       | E.Withheld_loop _ | E.Withheld_quorum_short _
       | E.Withheld_gate_unread _ | E.Withheld_gate_shut _ | E.Passed_on _
       | E.Trigger_addon_refresh _ | E.Trigger_addon_act _
       | E.Trigger_fusion_deliberate _ | E.Trigger_patch_walk _ ->
           Alcotest.fail "a desk template only wakes Keepers")

(* Each step's wakes are checked, and then that the walk rang every cable the
   template carries. *)
let walk doc ~rosters steps =
  let rung =
    List.concat_map
      (fun (label, event, expected) ->
        let woke = wakes doc ~rosters event in
        Alcotest.(check (list (pair string string))) label expected woke;
        List.map snd woke)
      steps
  in
  Alcotest.(check (list string))
    "every cable rings in the walk"
    (List.sort_uniq String.compare
       (List.map (fun (c : S.cable) -> c.id) doc.Patchbay_toml.cables))
    (List.sort_uniq String.compare rung)

let posted ~board ~post_id =
  P.Board_moved
    {
      event_id = "post-" ^ post_id;
      board = Some (slug board);
      post_id;
      move = P.Post_published;
      actor = Some "requester";
    }

let created ~goal ~actor task_id =
  P.Task_moved
    {
      event_id = "created-" ^ task_id;
      task_id;
      move = P.Created;
      goals = P.Goals_linked [ goal ];
      revision_digest = "created:" ^ task_id;
      actor = Some actor;
    }

let judged ?flaw_progress ~goal ~producer ~task_id ~verification_id verdict =
  P.Verdict_given
    {
      event_id = "verdict-" ^ verification_id;
      task_id;
      verification_id;
      verdict;
      flaw_progress;
      goals = P.Goals_linked [ goal ];
      producer = Some producer;
      actor = Some "verifier-run";
    }

let checked ~goal ~group ~check ~keeper ~task_id ~run_id ending =
  P.Check_finished
    {
      finish =
        {
          run_id;
          group = slug group;
          check = slug check;
          keeper_name = keeper;
          task_id;
          ending;
          revision_digest = "digest-" ^ run_id;
        };
      goals = P.Goals_linked [ goal ];
    }

let goal_moved ~goal phase =
  P.Goal_recorded
    {
      event_id = "goal-" ^ S.goal_phase_to_string phase;
      goal_id = goal;
      move = P.Phase_moved phase;
      revision_digest = "goal:" ^ S.goal_phase_to_string phase;
      actor = None;
    }

let failed step rest : Keeper_check_ending.failed_steps =
  Failure_progress_laws.Items (step, rest)

(* Each desk a template carries: the connections its seat asks for, and each
   check it defines with whether the box and the harness are left to the
   operator, and the steps the check may report. *)
let desks id =
  let groups =
    match
      List.find_opt
        (fun (t : Masc.Patchbay_templates.template) -> String.equal t.patch.id id)
        (Masc.Patchbay_templates.shipped ()).templates
    with
    | Some t -> t.groups
    | None -> Alcotest.failf "%s is not shipped" id
  in
  List.map
    (fun (g : Keeper_group_config.t) ->
      ( FC.slug_to_string g.id,
        g.required_identities,
        List.map
          (fun (c : Keeper_group_check.t) ->
            ( FC.slug_to_string c.name,
              Option.is_none c.runner && Option.is_none c.harness_sha256,
              c.steps ))
          g.checks ))
    groups

(* concept-page-workshop: a request on the Board becomes one page. *)

let workshop = "concept-page-workshop"

let workshop_rosters =
  [
    roster "concept-intake" "intake";
    roster "concept-design" "designer";
    roster "concept-figure" "illustrator";
    roster "concept-lead" "lead";
    roster "concept-publish" "publisher";
  ]

(* A failure the desk can still mend, a check pass, a rejection and a Goal
   waiting for the person ring no cable: masc tells the desk itself, and only
   an approval hands the page on. *)
let test_workshop_walk () =
  let doc = template workshop in
  let goal = "concept-page-refrigerator" in
  let created = created ~goal and judged = judged ~goal and goal_moved = goal_moved ~goal in
  let checked = checked ~goal in
  let design = checked ~group:"concept-design" ~check:"design" ~keeper:"designer" ~task_id:"design-1" in
  let figure = checked ~group:"concept-figure" ~check:"page" ~keeper:"illustrator" ~task_id:"figure-1" in
  let render = failed "render" [] in
  let lead cable = [ ("lead", cable) ] in
  walk doc ~rosters:workshop_rosters
    [
      ( "a request on the Board wakes the intake desk",
        posted ~board:"concept-requests" ~post_id:"p-1",
        [ ("intake", "request-to-intake") ] );
      ( "the intake desk's design Task wakes the design desk",
        created ~actor:"intake" "design-1",
        [ ("designer", "intake-to-design") ] );
      ( "a design that fails the check at two steps",
        design ~run_id:"run-d1"
          (Judged (Failed { steps = failed "facts" [ "requires" ]; progress = First })),
        [] );
      ( "then at one",
        design ~run_id:"run-d2"
          (Judged (Failed { steps = failed "facts" []; progress = Shrunk })),
        [] );
      ( "and at the same one again",
        design ~run_id:"run-d3"
          (Judged
             (Stopped
                (Not_shrinking { previous = failed "facts" []; current = failed "facts" [] }))),
        lead "design-check-stopped-to-lead" );
      ( "a design check that prints no verdict",
        design ~run_id:"run-d4" (Not_judged "the last line is not JSON"),
        lead "design-check-invalid-to-lead" );
      ( "a design check past its limit",
        design ~run_id:"run-d5" (Timed_out { limit_sec = 120 }),
        lead "design-check-invalid-to-lead" );
      ("the design passes", design ~run_id:"run-d6" (Judged Passed), []);
      ( "the review rejects the design with flaws",
        judged ~flaw_progress:S.Flaw_progress.First ~producer:"designer" ~task_id:"design-1"
          ~verification_id:"vrf-d1" S.Verdict_rejected,
        [] );
      ( "and again with flaws that did not shrink",
        judged ~flaw_progress:S.Flaw_progress.Not_shrinking ~producer:"designer"
          ~task_id:"design-1" ~verification_id:"vrf-d2" S.Verdict_rejected,
        lead "design-verdict-stopped-to-lead" );
      ( "the approved design wakes the figure desk",
        judged ~producer:"designer" ~task_id:"design-1" ~verification_id:"vrf-d3"
          S.Verdict_approved,
        [ ("illustrator", "design-approved-to-figure") ] );
      ( "the figure desk's own Task wakes no desk",
        created ~actor:"illustrator" "figure-1",
        [] );
      ( "a page that fails at render",
        figure ~run_id:"run-f1" (Judged (Failed { steps = render; progress = First })),
        [] );
      ( "the page check says fixing will not help",
        figure ~run_id:"run-f2" (Judged (Stopped (By_check "secret string in page"))),
        lead "figure-check-stopped-to-lead" );
      ( "a page check past its limit",
        figure ~run_id:"run-f3" (Timed_out { limit_sec = 600 }),
        lead "figure-check-invalid-to-lead" );
      ("the page passes", figure ~run_id:"run-f4" (Judged Passed), []);
      ( "the review stops shrinking the page's flaws",
        judged ~flaw_progress:S.Flaw_progress.Not_shrinking ~producer:"illustrator"
          ~task_id:"figure-1" ~verification_id:"vrf-f1" S.Verdict_rejected,
        lead "figure-verdict-stopped-to-lead" );
      ( "the approved page wakes the lead",
        judged ~producer:"illustrator" ~task_id:"figure-1" ~verification_id:"vrf-f2"
          S.Verdict_approved,
        lead "figure-approved-to-lead" );
      ( "the Goal waits for the person",
        goal_moved S.Goal_awaiting_confirmation,
        [] );
      ( "the person confirms the Goal and the publish desk wakes",
        goal_moved S.Goal_completed,
        [ ("publisher", "confirmed-to-publish") ] );
    ]

(* The desks hear only their own Board, their own groups and their own
   checks. *)
let test_workshop_ignores_what_is_not_its_own () =
  let doc = template workshop in
  let goal = "concept-page-refrigerator" in
  let created = created ~goal and judged = judged ~goal and checked = checked ~goal in
  let woke event = wakes doc ~rosters:workshop_rosters event in
  let none label event =
    Alcotest.(check (list (pair string string))) label [] (woke event)
  in
  none "a post on another Board" (posted ~board:"other-requests" ~post_id:"p-2");
  none "a comment on the request Board"
    (P.Board_moved
       {
         event_id = "comment-1";
         board = Some (slug "concept-requests");
         post_id = "p-1";
         move = P.Comment_published { comment_id = "c-1" };
         actor = Some "requester";
       });
  none "a Task the lead creates" (created ~actor:"lead" "lead-1");
  none "an approval of the lead's own Task"
    (judged ~producer:"lead" ~task_id:"lead-1" ~verification_id:"vrf-l1"
       S.Verdict_approved);
  none "another group's check that stops"
    (checked ~group:"other-desk" ~check:"page" ~keeper:"illustrator" ~task_id:"figure-1"
       ~run_id:"run-o1" (Judged (Stopped (By_check "secret string in page"))))

(* The publish desk is the one seat that asks for a connection, and the two
   working desks carry their checks without a box or a harness: the operator
   fills those in. *)
let test_workshop_desks_carry_their_seat_and_checks () =
  Alcotest.(check (list (triple string (list string) (list (triple string bool (list string))))))
    "desks"
    [
      ("concept-design", [], [ ("design", true, [ "schema"; "facts"; "requires" ]) ]);
      ( "concept-figure",
        [],
        [ ("page", true, [ "schema"; "render"; "text-overlap"; "provenance" ]) ] );
      ("concept-intake", [], []);
      ("concept-lead", [], []);
      ("concept-publish", [ "cloudflare" ], []);
    ]
    (desks workshop)

(* op-ed-desk: the second template runs on the same words and no engine
   change (RFC success bar 2). A pitch on the Board becomes one op-ed. *)

let op_ed = "op-ed-desk"

let op_ed_rosters =
  [
    roster "op-ed-editors" "editor";
    roster "op-ed-writers" "writer";
    roster "op-ed-publishers" "publisher";
  ]

let test_op_ed_walk () =
  let doc = template op_ed in
  let goal = "op-ed-four-day-week" in
  let created = created ~goal and judged = judged ~goal and goal_moved = goal_moved ~goal in
  let facts = checked ~goal ~group:"op-ed-writers" ~check:"facts" ~keeper:"writer" ~task_id:"draft-1" in
  let quotes = failed "quotes" [] in
  let editor cable = [ ("editor", cable) ] in
  walk doc ~rosters:op_ed_rosters
    [
      ( "a pitch on the Board wakes the editors",
        posted ~board:"op-ed-pitches" ~post_id:"p-1",
        editor "pitch-to-editors" );
      ( "the editor's draft Task wakes a writer",
        created ~actor:"editor" "draft-1",
        [ ("writer", "assignment-to-writers") ] );
      ( "the writer's own Task wakes no desk",
        created ~actor:"writer" "notes-1",
        [] );
      ( "a draft that fails the fact check at two steps",
        facts ~run_id:"run-1"
          (Judged (Failed { steps = failed "citations" [ "quotes" ]; progress = First })),
        [] );
      ( "then at one",
        facts ~run_id:"run-2" (Judged (Failed { steps = quotes; progress = Shrunk })),
        [] );
      ( "and at the same one again",
        facts ~run_id:"run-3"
          (Judged (Stopped (Not_shrinking { previous = quotes; current = quotes }))),
        editor "facts-stopped-to-editors" );
      ( "a fact check that prints no verdict",
        facts ~run_id:"run-4" (Not_judged "the last line is not JSON"),
        editor "facts-invalid-to-editors" );
      ( "a fact check that runs past its limit",
        facts ~run_id:"run-5" (Timed_out { limit_sec = 300 }),
        editor "facts-invalid-to-editors" );
      ("the draft passes", facts ~run_id:"run-6" (Judged Passed), []);
      ( "the editorial review rejects it with flaws",
        judged ~flaw_progress:S.Flaw_progress.First ~producer:"writer" ~task_id:"draft-1"
          ~verification_id:"vrf-1" S.Verdict_rejected,
        [] );
      ( "and again with flaws that did not shrink",
        judged ~flaw_progress:S.Flaw_progress.Not_shrinking ~producer:"writer"
          ~task_id:"draft-1" ~verification_id:"vrf-2" S.Verdict_rejected,
        editor "edit-stopped-to-editors" );
      ( "the approved draft wakes the editors",
        judged ~producer:"writer" ~task_id:"draft-1" ~verification_id:"vrf-3"
          S.Verdict_approved,
        editor "draft-approved-to-editors" );
      ("the Goal waits for the person", goal_moved S.Goal_awaiting_confirmation, []);
      ( "the person confirms the Goal and the publishers wake",
        goal_moved S.Goal_completed,
        [ ("publisher", "confirmed-to-publishers") ] );
    ]

(* A cable hears one jack of one source. The pitch Board rings for posts, so
   the comments the editors and the publishers leave there wake no desk, and
   the writers' check cables hear only the writers' own checks. The editors'
   and the publishers' outputs carry no cable at all. *)
let test_op_ed_ignores_what_is_not_its_own () =
  let doc = template op_ed in
  let goal = "op-ed-four-day-week" in
  let created = created ~goal and judged = judged ~goal and checked = checked ~goal in
  let none label event =
    Alcotest.(check (list (pair string string)))
      label [] (wakes doc ~rosters:op_ed_rosters event)
  in
  none "a post on the concept page Board" (posted ~board:"concept-requests" ~post_id:"p-2");
  none "a comment on the pitch Board"
    (P.Board_moved
       {
         event_id = "comment-1";
         board = Some (slug "op-ed-pitches");
         post_id = "p-1";
         move = P.Comment_published { comment_id = "c-1" };
         actor = Some "editor";
       });
  none "another group's fact check that stops"
    (checked ~group:"other-desk" ~check:"facts" ~keeper:"writer" ~task_id:"draft-1"
       ~run_id:"run-o1" (Judged (Stopped (By_check "a quote has no source"))));
  none "a Task the publishers create" (created ~actor:"publisher" "release-1");
  none "an approval of the editors' own Task"
    (judged ~producer:"editor" ~task_id:"desk-1" ~verification_id:"vrf-e1"
       S.Verdict_approved)

let test_op_ed_desks_carry_their_seat_and_checks () =
  Alcotest.(check (list (triple string (list string) (list (triple string bool (list string))))))
    "desks"
    [
      ("op-ed-editors", [], []);
      ("op-ed-publishers", [ "github" ], []);
      ("op-ed-writers", [], [ ("facts", true, [ "citations"; "quotes"; "numbers" ]) ]);
    ]
    (desks op_ed)

let () =
  Alcotest.run "Patchbay_workshop_templates"
    [
      ( "concept-page-workshop",
        [
          Alcotest.test_case "a request walks every desk and every cable rings"
            `Quick test_workshop_walk;
          Alcotest.test_case "it ignores what is not its own" `Quick
            test_workshop_ignores_what_is_not_its_own;
          Alcotest.test_case "its desks carry their seat and their checks"
            `Quick test_workshop_desks_carry_their_seat_and_checks;
        ] );
      ( "op-ed-desk",
        [
          Alcotest.test_case "a pitch walks every desk and every cable rings"
            `Quick test_op_ed_walk;
          Alcotest.test_case "it ignores what is not its own" `Quick
            test_op_ed_ignores_what_is_not_its_own;
          Alcotest.test_case "its desks carry their seat and their checks"
            `Quick test_op_ed_desks_carry_their_seat_and_checks;
        ] );
    ]

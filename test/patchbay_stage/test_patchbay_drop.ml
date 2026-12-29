module FC = Patchbay_first_class
module BL = Patchbay_bay_layout
module Board = Patchbay_drop_board
module Intake = Patchbay_drop_intake
module Drop = Patchbay_drop

let ok_str ~ctx = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" ctx msg

let slug_exn s = ok_str ~ctx:("slug:" ^ s) (FC.validate_slug s)
let out_exn s = ok_str ~ctx:("out:" ^ s) (FC.parse_out_jack s)
let in_exn s = ok_str ~ctx:("in:" ^ s) (FC.parse_in_jack s)

let cable id from_s to_s : BL.cable_edge =
  { BL.id; BL.from_jack = out_exn from_s; BL.to_jack = in_exn to_s }

let empty_ctx ?(is_admin = true) ?(operator_authority = false)
    ?(utilities = []) ?(walks = []) ?(mounted = []) ?(bays = []) ?(cables = [])
    () : Board.patch_context =
  {
    Board.patch_id = "main-patch";
    is_admin;
    operator_authority;
    utilities;
    walks;
    mounted;
    bays;
    cables;
    peer_patches = [];
    addon_catalog = [];
    known_keepers = [ "a"; "b"; "c"; "d"; "e" ];
    known_groups = [ slug_exn "builders"; slug_exn "reviewers" ];
    known_goals = [ "goal-42" ];
    known_fusions = [ slug_exn "joj" ];
    known_sub_boards = [ slug_exn "rfc" ];
    known_schedules = [ "daily-radio" ];
    known_tools = [ "masc_transition" ];
  }

let keeper name = FC.Mod_keeper name
let group id = FC.Mod_group (slug_exn id)
let bound addr = Board.Drag_module_bound addr
let template tpl = Board.Drag_module_template tpl
let from_jack jack = Board.Drag_cable_from_jack (out_exn jack)
let from_card addr = Board.Drag_cable_from_card addr
let on_gap insert_index = Board.Snap_bay_gap { insert_index }
let on_cable cable_id = Board.Snap_cable_splice { cable_id }
let on_jack jack = Board.Snap_in_jack (in_exn jack)
let on_card addr = Board.Snap_in_card addr
let text s = Intake.Ans_string s

let lands ~ctx subject target =
  Patchbay_drop_target.evaluate_target_compatibility ~ctx ~subject target

let drop ~ctx ?(answers = []) subject target =
  ok_str ~ctx:"layout" (Drop.drop ~ctx ~subject ~target ~answers)

let question_ids (qs : Intake.intake_question list) =
  List.map (fun (q : Intake.intake_question) -> q.field_id) qs

let describe = function
  | Drop.Committed _ -> "committed"
  | Drop.Refused reason -> "refused: " ^ Board.refusal_reason_to_string reason
  | Drop.Needs_answers { questions; rejected } ->
      Printf.sprintf "asks [%s]%s"
        (String.concat "; " (question_ids questions))
        (match rejected with
        | None -> ""
        | Some rejection -> ", " ^ Drop.rejection_to_string rejection)

let committed what = function
  | Drop.Committed commit -> commit
  | (Drop.Refused _ | Drop.Needs_answers _) as other ->
      Alcotest.failf "%s: expected a commit, got %s" what (describe other)

let asked what = function
  | Drop.Needs_answers { questions; rejected = None } -> questions
  | ( Drop.Committed _ | Drop.Refused _
    | Drop.Needs_answers { questions = _; rejected = Some _ } ) as other ->
      Alcotest.failf "%s: expected questions, got %s" what (describe other)

let rejected what = function
  | Drop.Needs_answers { questions; rejected = Some rejection } ->
      (questions, rejection)
  | ( Drop.Committed _ | Drop.Refused _
    | Drop.Needs_answers { questions = _; rejected = None } ) as other ->
      Alcotest.failf "%s: expected rejected answers, got %s" what (describe other)

let check_asks what expected outcome =
  Alcotest.(check (list string)) what expected (question_ids (asked what outcome))

let bay_strings (commit : Intake.dock_commit) =
  List.map
    (fun (b : BL.stage_bay) -> List.map FC.module_addr_to_string b.BL.modules)
    commit.layout.BL.bays

let check_bays what expected commit =
  Alcotest.(check (list (list string))) what expected (bay_strings commit)

let cable_strings (commit : Intake.dock_commit) =
  List.map
    (fun (c : BL.cable_edge) ->
      FC.out_jack_to_string c.from_jack ^ " -> " ^ FC.in_jack_to_string c.to_jack)
    commit.cables

(* The keys a select question offers, or none when it is not asked. *)
let option_keys questions field_id =
  match
    List.find_opt
      (fun (q : Intake.intake_question) -> String.equal q.field_id field_id)
      questions
  with
  | Some { kind = Intake.Q_select_one { options; _ }; _ } ->
      List.map (fun (o : Intake.intake_option) -> o.key) options
  | Some _ | None -> []

let refused what ~expected = function
  | Error reason when expected reason -> ()
  | Error reason ->
      Alcotest.failf "%s: refused for another reason: %s" what
        (Board.refusal_reason_to_string reason)
  | Ok () -> Alcotest.failf "%s: must be refused" what

let is_output_only = function
  | Board.Refuse_output_only_target _ -> true
  | _ -> false

let is_duplicate = function Board.Refuse_duplicate_cable _ -> true | _ -> false

let is_payload_mismatch = function
  | Board.Refuse_incompatible_payload_refs _ -> true
  | _ -> false

let needs_operator = function
  | Board.Refuse_operator_authority_required _ -> true
  | _ -> false

let no_ports = function Board.Refuse_no_compatible_ports _ -> true | _ -> false

(* ------------------------------------------------------------------------- *)
(* Where a drag may land                                                     *)
(* ------------------------------------------------------------------------- *)

let test_targets_a_drag_may_not_land_on () =
  let ctx =
    empty_ctx
      ~cables:[ cable "a-to-b" "addon:r/a.out.obs" "addon:r/b.in.refresh" ]
      ()
  in
  refused "a cable onto a tool card" ~expected:is_output_only
    (lands ~ctx
       (from_jack "keeper:a.out.turn_closed")
       (on_card (FC.Mod_tool "masc_transition")));
  refused "a tool into a cable" ~expected:is_output_only
    (lands ~ctx (bound (FC.Mod_tool "hourly")) (on_cable "a-to-b"));
  refused "a loop of add-ons with no turn in it"
    ~expected:(function Board.Refuse_turnless_cycle _ -> true | _ -> false)
    (lands ~ctx (from_jack "addon:r/b.out.obs") (on_jack "addon:r/a.in.refresh"));
  List.iter
    (fun (what, subject, target) ->
      refused what ~expected:is_payload_mismatch (lands ~ctx subject target))
    [
      ( "all_idle to a Fusion jack",
        from_jack "group:builders.out.all_idle",
        on_jack "fusion:joj.in.deliberate" );
      ( "all_idle to a Fusion card",
        from_jack "group:builders.out.all_idle",
        on_card (FC.Mod_fusion (slug_exn "joj")) );
      ( "a tick to route_owner",
        from_jack "schedule:daily-radio.out.tick",
        on_jack "group:builders.in.route_owner" );
    ];
  let idle =
    empty_ctx
      ~cables:[ cable "idle-c" "group:builders.out.all_idle" "keeper:b.in.inbox" ]
      ()
  in
  refused "a Fusion into an all_idle cable" ~expected:is_payload_mismatch
    (lands ~ctx:idle (bound (FC.Mod_fusion (slug_exn "joj"))) (on_cable "idle-c"))

let test_a_second_cable_between_the_same_jacks () =
  let gate = FC.Mod_utility (slug_exn "counting") in
  let ctx =
    empty_ctx
      ~utilities:
        [
          {
            Board.id = slug_exn "counting";
            kind = FC.Util_gate;
            gate_expr = Some "true";
          };
        ]
      ~cables:[ cable "art-b" "utility:counting.out.fire" "keeper:b.in.inbox" ]
      ()
  in
  List.iter
    (fun (what, subject, target) ->
      refused what ~expected:is_duplicate (lands ~ctx subject target))
    [
      ( "jack to card",
        from_jack "utility:counting.out.fire",
        on_card (keeper "b") );
      ("card to jack", from_card gate, on_jack "keeper:b.in.inbox");
      ("card to card", from_card gate, on_card (keeper "b"));
    ]

let test_a_patch_that_cannot_be_laid_out () =
  let ctx =
    empty_ctx
      ~cables:
        [
          cable "same" "keeper:a.out.turn_closed" "keeper:b.in.inbox";
          cable "same" "keeper:b.out.turn_closed" "keeper:c.in.inbox";
        ]
      ()
  in
  refused "two cables with one id"
    ~expected:(function
      | Board.Refuse_invalid_patch_layout (BL.Duplicate_cable_id "same") -> true
      | _ -> false)
    (lands ~ctx (bound (keeper "d")) (on_gap 0))

let test_schedule_targets () =
  let ctx =
    empty_ctx
      ~cables:[ cable "clock" "schedule:daily-radio.out.tick" "keeper:a.in.inbox" ]
      ()
  in
  let check label subject target expected =
    Alcotest.(check bool) label expected (Result.is_ok (lands ~ctx subject target))
  in
  List.iter
    (fun subject ->
      check "group broadcast" subject (on_jack "group:builders.in.broadcast") false;
      check "group card" subject (on_card (group "builders")) false;
      check "add-on card" subject
        (on_card (FC.Mod_addon { run_id = "run1"; installation_id = "player" }))
        false;
      check "Keeper card" subject (on_card (keeper "b")) true)
    [
      from_card (FC.Mod_schedule "daily-radio");
      from_jack "schedule:daily-radio.out.tick";
      from_jack "schedule:daily-radio.out.all";
    ];
  check "bound group splice" (bound (group "builders")) (on_cable "clock") false;
  check "group template splice" (template Board.Tpl_group) (on_cable "clock") false;
  check "Keeper template splice" (template Board.Tpl_keeper) (on_cable "clock") true

(* ------------------------------------------------------------------------- *)
(* Drops that ask nothing                                                    *)
(* ------------------------------------------------------------------------- *)

let test_a_bound_module_lands_at_once () =
  let serial =
    empty_ctx
      ~cables:
        [
          cable "c1" "keeper:a.out.turn_closed" "keeper:b.in.inbox";
          cable "c2" "keeper:b.out.turn_closed" "keeper:c.in.inbox";
          cable "c3" "keeper:c.out.turn_closed" "keeper:d.in.inbox";
        ]
      ()
  in
  let commit =
    committed "a new last bay" (drop ~ctx:serial (bound (keeper "e")) (on_gap 4))
  in
  check_bays "five serial bays"
    [ [ "keeper:a" ]; [ "keeper:b" ]; [ "keeper:c" ]; [ "keeper:d" ]; [ "keeper:e" ] ]
    commit;
  Alcotest.(check int) "five pinned bays" 5 (List.length commit.bays);
  let diamond =
    empty_ctx
      ~cables:
        [
          cable "fa" "group:ga.out.task_submitted" "keeper:a.in.inbox";
          cable "fb" "group:ga.out.task_submitted" "keeper:b.in.inbox";
          cable "fc" "group:ga.out.task_submitted" "keeper:c.in.inbox";
          cable "ja" "keeper:a.out.task_submitted" "keeper:na.in.inbox";
          cable "jb" "keeper:b.out.task_submitted" "keeper:na.in.inbox";
          cable "jc" "keeper:c.out.task_submitted" "keeper:na.in.inbox";
        ]
      ()
  in
  drop ~ctx:diamond (bound (keeper "d"))
    (Board.Snap_bay_slot { bay_index = 1; slot_index = 3 })
  |> committed "a new last slot"
  |> check_bays "keeper:d under the other three"
       [
         [ "group:ga" ];
         [ "keeper:a"; "keeper:b"; "keeper:c"; "keeper:d" ];
         [ "keeper:na" ];
       ]

let test_a_plain_cable_lands_at_once () =
  let ctx = empty_ctx ~mounted:[ keeper "a"; keeper "b" ] () in
  let commit =
    committed "jack to jack"
      (drop ~ctx (from_jack "keeper:a.out.turn_closed") (on_jack "keeper:b.in.inbox"))
  in
  Alcotest.(check int) "one cable added" 1 (List.length commit.added_cables);
  check_bays "two bays after the cable" [ [ "keeper:a" ]; [ "keeper:b" ] ] commit

(* ------------------------------------------------------------------------- *)
(* Drops that ask                                                            *)
(* ------------------------------------------------------------------------- *)

let test_a_template_asks_what_it_is () =
  let ctx = empty_ctx ~mounted:[ keeper "a" ] () in
  let drop ?answers () = drop ~ctx ?answers (template Board.Tpl_addon) (on_gap 1) in
  check_asks "an add-on's two names" [ "run_id"; "installation_id" ] (drop ());
  let questions, rejection =
    rejected "a blank name"
      (drop
         ~answers:[ ("run_id", text "run1"); ("installation_id", text " ") ]
         ())
  in
  Alcotest.(check (list string)) "the same questions come back"
    [ "run_id"; "installation_id" ] (question_ids questions);
  (match rejection with
  | Drop.Answer_invalid { field_id = "installation_id"; detail = _ } -> ()
  | Drop.Answer_invalid _ | Drop.Answer_missing _ | Drop.Answers_refused _ ->
      Alcotest.failf "expected installation_id to be wrong, got %s"
        (Drop.rejection_to_string rejection));
  drop ~answers:[ ("run_id", text "run1"); ("installation_id", text "ego.main") ] ()
  |> committed "both names"
  |> check_bays "the add-on in its bay" [ [ "keeper:a" ]; [ "addon:run1/.ego%2Emain" ] ]

let test_a_group_card_asks_which_input () =
  let drop ?answers () =
    drop ~ctx:(empty_ctx ()) ?answers
      (from_jack "group:ga.out.task_submitted")
      (on_card (group "reviewers"))
  in
  let questions = asked "group inputs" (drop ()) in
  Alcotest.(check (list string)) "the jack and the quorum" [ "in_port"; "quorum_k" ]
    (question_ids questions);
  let owner = FC.in_port_to_string FC.In_group_route_owner in
  if not (List.mem owner (option_keys questions "in_port")) then
    Alcotest.fail "the owner should be offered for a Task submission";
  let routed = committed "choose the owner" (drop ~answers:[ ("in_port", text owner) ] ()) in
  (match routed.cables with
   | [wire] ->
       Alcotest.(check bool) "route the task to its owner in the chosen group" true
         (FC.equal_module_addr wire.to_jack.target (group "reviewers")
          && FC.equal_in_port wire.to_jack.port FC.In_group_route_owner)
   | _ -> Alcotest.fail "expected one owner route");
  let commit =
    committed "a quorum of three"
      (drop ~answers:[ ("in_port", text "quorum"); ("quorum_k", Intake.Ans_int 3) ] ())
  in
  Alcotest.(check (list string)) "the quorum jack"
    [ "group:ga.out.task_submitted -> group:reviewers.in.quorum:3" ]
    (cable_strings commit)

let test_operator_authority () =
  let subject = from_jack "group:reviewers.out.verdict_approved" in
  let act = on_jack "addon:r/pub.in.act:publish" in
  let fusion = on_card (FC.Mod_fusion (slug_exn "joj")) in
  let not_admin = empty_ctx ~is_admin:false () in
  let not_admin_on_operator_patch =
    empty_ctx ~is_admin:false ~operator_authority:true ()
  in
  List.iter
    (fun (what, ctx, subject, target) ->
      refused what ~expected:needs_operator (lands ~ctx subject target))
    [
      ("an act jack", not_admin, subject, act);
      ("a Fusion card", not_admin, subject, fusion);
      ("an act jack of an operator patch", not_admin_on_operator_patch, subject, act);
      ( "a move on an operator patch",
        not_admin_on_operator_patch,
        bound (keeper "a"),
        on_gap 0 );
    ];
  let ctx = empty_ctx () in
  List.iter
    (fun (what, target) ->
      let drop ?answers () = drop ~ctx ?answers subject target in
      let answer confirmed =
        [ ("confirm_operator_authority", Intake.Ans_bool confirmed) ]
      in
      check_asks what [ "confirm_operator_authority" ] (drop ());
      (match rejected what (drop ~answers:(answer false) ()) with
      | _, Drop.Answers_refused (Board.Refuse_operator_authority_required _) -> ()
      | _, rejection ->
          Alcotest.failf "%s: declining gave %s" what
            (Drop.rejection_to_string rejection));
      Alcotest.(check bool) what true
        (committed what (drop ~answers:(answer true) ())).operator_authority)
    [ ("an act jack", act); ("a Fusion card", fusion) ]

let test_a_loop_asks_how_it_wakes () =
  let ctx =
    empty_ctx
      ~cables:
        [
          cable "fwd" "group:builders.out.task_submitted"
            "group:reviewers.in.dispatch_one";
        ]
      ()
  in
  let drop ?answers () =
    drop ~ctx ?answers
      (from_jack "group:reviewers.out.verdict_rejected")
      (on_jack "group:builders.in.route_owner")
  in
  check_asks "the way back" [ "exclude_actor"; "wake_mode" ] (drop ());
  let commit =
    committed "an answered loop"
      (drop
         ~answers:
           [ ("exclude_actor", Intake.Ans_bool true); ("wake_mode", text "at_tick") ]
         ())
  in
  Alcotest.(check (list (pair bool string))) "as answered" [ (true, "at_tick") ]
    (List.map
       (fun (added : Intake.committed_cable_meta) ->
         (added.exclude_actor, FC.wake_mode_to_string added.wake))
       commit.added_cables)

(* ------------------------------------------------------------------------- *)
(* Modules spliced into a cable                                              *)
(* ------------------------------------------------------------------------- *)

let spliced_ctx =
  empty_ctx
    ~utilities:
      [
        {
          Board.id = slug_exn "review-gate";
          kind = FC.Util_gate;
          gate_expr = Some "approval_clear";
        };
        {
          Board.id = slug_exn "verdict-sw";
          kind = FC.Util_switch [ "ok"; "fix" ];
          gate_expr = None;
        };
      ]
    ~cables:
      [
        cable "c1" "keeper:a.out.turn_closed" "keeper:b.in.inbox";
        cable "bc" "keeper:a.out.turn_closed" "group:reviewers.in.broadcast";
      ]
    ()

let splice ?answers subject cable_id =
  drop ~ctx:spliced_ctx ?answers subject (on_cable cable_id)

(* Whether each half of the cut cable leaves its own actor out, and when it
   wakes: the half into the module first. *)
let halves (commit : Intake.dock_commit) =
  List.map
    (fun (added : Intake.committed_cable_meta) ->
      (added.exclude_actor, FC.wake_mode_to_string added.wake))
    commit.added_cables

let check_halves what expected commit =
  Alcotest.(check (list (pair bool string))) what expected (halves commit)

let check_second_half_leaves what expected (commit : Intake.dock_commit) =
  Alcotest.(check (list string)) what [ expected ]
    (List.filteri (fun i _ -> i = 1) commit.added_cables
    |> List.map (fun (added : Intake.committed_cable_meta) ->
           FC.out_jack_to_string added.cable.BL.from_jack))

let test_utilities_in_a_cable () =
  let gate =
    committed "a gate asks nothing"
      (splice (bound (FC.Mod_utility (slug_exn "review-gate"))) "c1")
  in
  Alcotest.(check (list string)) "the cut cable is gone" [ "c1" ] gate.removed_cable_ids;
  Alcotest.(check int) "two cables in its place" 2 (List.length gate.added_cables);
  let switch = bound (FC.Mod_utility (slug_exn "verdict-sw")) in
  check_asks "which branch goes on" [ "out_port" ] (splice switch "c1");
  splice ~answers:[ ("out_port", text "branch:fix") ] switch "c1"
  |> committed "the fix branch"
  |> check_second_half_leaves "from the fix branch" "utility:verdict-sw.out.branch:fix"

let test_a_splice_that_closes_a_loop () =
  (* keeper:a into its own cable to keeper:b: the first half goes from a to a. *)
  check_asks "a bound Keeper" [ "exclude_actor"; "wake_mode" ]
    (splice (bound (keeper "a")) "c1");
  splice ~answers:[ ("wake_mode", text "at_tick") ] (bound (keeper "a")) "c1"
  |> committed "only the wake answered"
  |> check_halves "only the half in the loop takes the answer"
       [ (true, "at_tick"); (false, "now") ];
  (* A template closes the loop only once its name is known. *)
  let named = [ ("keeper_name", text "a") ] in
  check_asks "a Keeper to name" [ "keeper_name" ]
    (splice (template Board.Tpl_keeper) "c1");
  let questions, rejection =
    rejected "a name that closes the loop"
      (splice ~answers:named (template Board.Tpl_keeper) "c1")
  in
  Alcotest.(check (list string)) "the loop's questions follow the name"
    [ "keeper_name"; "exclude_actor"; "wake_mode" ] (question_ids questions);
  (match rejection with
  | Drop.Answer_missing "exclude_actor" -> ()
  | Drop.Answer_missing _ | Drop.Answer_invalid _ | Drop.Answers_refused _ ->
      Alcotest.failf "expected exclude_actor to be missing, got %s"
        (Drop.rejection_to_string rejection));
  splice
    ~answers:(("exclude_actor", Intake.Ans_bool true) :: named)
    (template Board.Tpl_keeper) "c1"
  |> committed "the loop answered"
  |> check_halves "the half in the loop leaves its actor out"
       [ (true, "now"); (false, "now") ]

let test_a_spliced_group_takes_each_ports_default () =
  splice
    ~answers:[ ("in_port", text "dispatch_one"); ("out_port", text "task_submitted") ]
    (bound (group "builders"))
    "bc"
  |> committed "dispatch_one in, broadcast out"
  |> check_halves "each port's own default" [ (true, "now"); (false, "at_tick") ]

let test_a_spliced_template_asks_its_output () =
  let switch = template Board.Tpl_utility_switch in
  let named =
    [
      ("utility_id", text "new-sw");
      ("branches", Intake.Ans_string_list [ "ok"; "fix" ]);
    ]
  in
  check_asks "a switch" [ "utility_id"; "branches"; "out_port" ] (splice switch "c1");
  (match rejected "no branch" (splice ~answers:named switch "c1") with
  | _, Drop.Answer_missing "out_port" -> ()
  | _, rejection ->
      Alcotest.failf "no branch gave %s" (Drop.rejection_to_string rejection));
  let with_branch branch = ("out_port", text branch) :: named in
  (match
     rejected "a branch it does not have"
       (splice ~answers:(with_branch "unknown") switch "c1")
   with
  | _, Drop.Answer_invalid { field_id = "out_port"; detail = _ } -> ()
  | _, rejection ->
      Alcotest.failf "an unknown branch gave %s" (Drop.rejection_to_string rejection));
  splice ~answers:(with_branch "fix") switch "c1"
  |> committed "the fix branch"
  |> check_second_half_leaves "from the fix branch" "utility:new-sw.out.branch:fix";
  let named_group in_port =
    [
      ("group_id", text "triage");
      ("in_port", text in_port);
      ("out_port", text "task_submitted");
    ]
  in
  check_asks "a group" [ "group_id"; "in_port"; "quorum_k"; "out_port" ]
    (splice (template Board.Tpl_group) "c1");
  splice ~answers:(named_group "dispatch_one") (template Board.Tpl_group) "c1"
  |> committed "a named group"
  |> check_second_half_leaves "from the chosen output" "group:triage.out.task_submitted";
  let idle =
    empty_ctx
      ~cables:[ cable "idle-c" "group:clock.out.all_idle" "keeper:b.in.inbox" ]
      ()
  in
  match
    rejected "route_owner has no task to route"
      (drop ~ctx:idle ~answers:(named_group "route_owner")
         (template Board.Tpl_group) (on_cable "idle-c"))
  with
  | _, Drop.Answers_refused (Board.Refuse_incompatible_payload_refs _) -> ()
  | _, rejection ->
      Alcotest.failf "all_idle into route_owner gave %s"
        (Drop.rejection_to_string rejection)

(* A Keeper spliced into a cable is woken by it: the splice asks for no
   input jack and offers no connector jack. *)
let test_a_spliced_keeper_takes_its_inbox () =
  let ctx =
    empty_ctx ~operator_authority:true
      ~cables:[ cable "c1" "keeper:b.out.turn_closed" "keeper:c.in.inbox" ]
      ()
  in
  let drop ?answers () =
    drop ~ctx ?answers (template Board.Tpl_keeper) (on_cable "c1")
  in
  check_asks "only the Keeper is asked" [ "keeper_name" ] (drop ());
  let commit =
    committed "a named Keeper" (drop ~answers:[ ("keeper_name", text "a") ] ())
  in
  Alcotest.(check (list string)) "through the inbox"
    [
      "keeper:a.out.turn_closed -> keeper:c.in.inbox";
      "keeper:b.out.turn_closed -> keeper:a.in.inbox";
    ]
    (List.sort String.compare (cable_strings commit))

(* ------------------------------------------------------------------------- *)
(* Tools and schedules                                                       *)
(* ------------------------------------------------------------------------- *)

let test_tool_results_and_saved_wires () =
  let call = "tool:masc_transition.out.called" in
  let ctx = empty_ctx ~cables:[ cable "saved" call "keeper:b.in.inbox" ] () in
  let target = on_card (keeper "a") in
  let drop ?answers () =
    drop ~ctx ?answers (from_card (FC.Mod_tool "masc_transition")) target
  in
  Alcotest.(check (list string)) "only the outcomes a tool run has"
    [ "failed"; "succeeded" ]
    (List.sort String.compare
       (option_keys (asked "a tool card" (drop ())) "out_port"));
  (match
     rejected "the call port of an old wire"
       (drop ~answers:[ ("out_port", text "called") ] ())
   with
  | _, Drop.Answer_invalid { field_id = "out_port"; detail = _ } -> ()
  | _, rejection ->
      Alcotest.failf "the call port gave %s" (Drop.rejection_to_string rejection));
  let commit = committed "a failure" (drop ~answers:[ ("out_port", text "failed") ] ()) in
  Alcotest.(check (list string)) "the old wire stays beside the new one"
    [ call; "tool:masc_transition.out.failed" ]
    (List.sort String.compare
       (List.map
          (fun (c : BL.cable_edge) -> FC.out_jack_to_string c.from_jack)
          commit.cables));
  refused "an event nothing produces" ~expected:no_ports
    (lands ~ctx (from_jack call) target)

let test_a_schedule_comes_from_the_visible_catalog () =
  let id = " DJ.out.밤\n" in
  let ctx =
    { (empty_ctx ~is_admin:false ()) with known_schedules = [ id; "DJ.out.밤" ] }
  in
  let hidden = FC.Mod_schedule "private-radio" in
  refused "a schedule that is not listed"
    ~expected:(function
      | Board.Refuse_invalid_subject_target_pair _ -> true
      | _ -> false)
    (lands ~ctx (bound hidden) (on_gap 0));
  let pinned = { BL.id = slug_exn "old-show"; title = "Old show"; modules = [ hidden ] } in
  (match lands ~ctx:{ ctx with bays = [ pinned ] } (bound hidden) (on_gap 0) with
  | Ok () -> ()
  | Error reason ->
      Alcotest.failf "a pinned schedule can still be moved: %s"
        (Board.refusal_reason_to_string reason));
  let drop ?answers () =
    drop ~ctx ?answers (template Board.Tpl_schedule) (on_gap 0)
  in
  check_asks "which schedule" [ "schedule_id" ] (drop ());
  (match
     rejected "a schedule that is not listed"
       (drop ~answers:[ ("schedule_id", text "private-radio") ] ())
   with
  | _, Drop.Answer_invalid { field_id = "schedule_id"; detail = _ } -> ()
  | _, rejection ->
      Alcotest.failf "an unlisted schedule gave %s"
        (Drop.rejection_to_string rejection));
  let commit =
    committed "a listed schedule" (drop ~answers:[ ("schedule_id", text id) ] ())
  in
  let is_it addr = FC.equal_module_addr (FC.Mod_schedule id) addr in
  Alcotest.(check bool) "it is the module dropped" true
    (Option.fold ~none:false ~some:is_it commit.focus_module);
  let doc =
    ok_str ~ctx:"schedule TOML" (Otoml_strings.parse (BL.render_bays_toml commit.bays))
  in
  match BL.bays_of_toml (Otoml.find doc Otoml.get_value [ "bays" ]) with
  | Ok [ { BL.modules = [ stored ]; _ } ] ->
      Alcotest.(check bool) "its id survives the bay's TOML" true (is_it stored)
  | Ok _ | Error _ -> Alcotest.fail "the schedule is not in the pinned bay"

(* ------------------------------------------------------------------------- *)
(* Walk cards and a Keeper's connector jacks                                 *)
(* ------------------------------------------------------------------------- *)

let walk_card = FC.Mod_walk (slug_exn "guest")
let keeper_a = keeper "a"

(* A walk card on the stages: a Keeper's Task runs the walk, and the walk's
   answer goes back to the Keeper's inbox. *)
let test_a_walk_is_wired_on_the_stages () =
  let walks : Board.walk_decl list = [ { walk_id = slug_exn "guest" } ] in
  let ctx = empty_ctx ~operator_authority:true ~walks () in
  let to_walk = drop ~ctx (from_card keeper_a) (on_card walk_card) in
  Alcotest.(check (list string)) "a walk has one input, so none is asked" []
    (option_keys (asked "to the walk" to_walk) "in_port");
  let wired_in =
    drop ~ctx
      ~answers:[ ("out_port", text "task_created") ]
      (from_card keeper_a) (on_card walk_card)
    |> committed "a Task runs the walk"
  in
  Alcotest.(check (list string)) "a Task runs the walk"
    [ "keeper:a.out.task_created -> walk:guest.in.run" ]
    (cable_strings wired_in);
  let ctx = empty_ctx ~operator_authority:true ~walks ~cables:wired_in.cables () in
  let back ?answers () = drop ~ctx ?answers (from_card walk_card) (on_card keeper_a) in
  let questions = asked "from the walk" (back ()) in
  Alcotest.(check (list string)) "what a walk did"
    [ "answered"; "blocked"; "failed" ]
    (option_keys questions "out_port");
  Alcotest.(check (list string)) "a walk's Keeper takes it in its inbox" []
    (option_keys questions "in_port");
  Alcotest.(check (list string)) "the answer goes back to the Keeper"
    [
      "keeper:a.out.task_created -> walk:guest.in.run";
      "walk:guest.out.answered -> keeper:a.in.inbox";
    ]
    (back ~answers:[ ("out_port", text "answered") ] ()
    |> committed "the walk's answer" |> cable_strings);
  (* Jack to jack: the walk's address resolves in the patch that declares it. *)
  let jack_to_jack walks =
    lands
      ~ctx:(empty_ctx ~operator_authority:true ~walks ())
      (from_jack "keeper:a.out.task_created")
      (on_jack "walk:guest.in.run")
  in
  Alcotest.(check bool) "a declared walk" true (Result.is_ok (jack_to_jack walks));
  refused "a walk the patch does not declare" ~expected:no_ports (jack_to_jack [])

(* Draw the two connector cables on the stages. Each one starts
   and ends on the same Keeper. *)
let test_a_guest_path_is_wired_on_the_stages () =
  let draw ctx out_port =
    let drop ?answers () = drop ~ctx ?answers (from_card keeper_a) (on_card keeper_a) in
    let questions = asked "a Keeper to itself" (drop ()) in
    let outputs = option_keys questions "out_port" in
    Alcotest.(check bool) "the remaining cable is offered" true (List.mem out_port outputs);
    Alcotest.(check bool) "the input is determined by the chosen output" false
      (List.mem "in_port" (question_ids questions));
    drop ~answers:[ ("out_port", text out_port) ] ()
    |> committed out_port
  in
  let to_turn =
    draw (empty_ctx ~operator_authority:true ()) "connector_message"
  in
  Alcotest.(check (list string)) "the guests' words open the guest turn"
    [ "keeper:a.out.connector_message -> keeper:a.in.connector_turn" ]
    (cable_strings to_turn);
  let both =
    draw
      (empty_ctx ~operator_authority:true ~cables:to_turn.cables ())
      "connector_answer"
  in
  Alcotest.(check (list string)) "the turn's answer goes to the guests"
    [
      "keeper:a.out.connector_message -> keeper:a.in.connector_turn";
      "keeper:a.out.connector_answer -> keeper:a.in.connector_reply";
    ]
    (cable_strings both);
  Alcotest.(check bool) "the patch stays an operator patch" true
    both.operator_authority;
  (* The new cable's writer selection is edited after drawing it. *)
  let reviewed =
    List.map
      (fun (cable : BL.cable_edge) ->
        match FC.with_connector_review cable.from_jack (slug_exn "check") with
        | Ok from_jack -> { cable with from_jack }
        | Error (_ : string) -> cable)
      both.cables
  in
  let beside = empty_ctx ~operator_authority:true ~cables:reviewed () in
  let next = draw beside "connector_answer" in
  (match List.rev next.cables with
   | added :: original :: _ ->
       Alcotest.(check bool) "the new cable can receive its own filter" true
         (not (String.equal added.id original.id)
          && Option.is_none (FC.connector_review added.from_jack)
          && Option.is_some (FC.connector_review original.from_jack))
   | _ -> Alcotest.fail "the existing reviewer was lost");
  Alcotest.(check bool) "jack-to-jack also accepts the draft" true
    (Result.is_ok (lands ~ctx:beside (from_jack "keeper:a.out.connector_answer")
                    (on_jack "keeper:a.in.connector_reply")));
  (* Jack to jack, as the TOML names them. *)
  let jack_to_jack ctx =
    lands ~ctx
      (from_jack "keeper:a.out.connector_message")
      (on_jack "keeper:a.in.connector_turn")
  in
  Alcotest.(check bool) "an operator wires a guest turn" true
    (Result.is_ok (jack_to_jack (empty_ctx ~operator_authority:true ())));
  refused "a caller who cannot give operator authority" ~expected:needs_operator
    (jack_to_jack (empty_ctx ~is_admin:false ()))

(* A connector jack is offered only on a cable from a Keeper back to itself, and
   only to a caller who can give the patch operator authority: a cable
   between two Keepers asks for no input, as before the guest path. *)
let test_guest_jacks_are_offered_on_the_keepers_own_cable () =
  let questions ctx dst =
    asked "a Keeper card has several outputs"
      (drop ~ctx (from_card keeper_a) (on_card dst))
  in
  let guest_outputs qs =
    List.filter
      (fun key -> List.mem key [ "connector_message"; "connector_answer" ])
      (option_keys qs "out_port")
  in
  let asks_input qs = List.mem "in_port" (question_ids qs) in
  let other = questions (empty_ctx ()) (keeper "b") in
  Alcotest.(check (list string)) "no guest output toward another Keeper" []
    (guest_outputs other);
  Alcotest.(check bool) "no input is asked of another Keeper" false (asks_input other);
  let not_admin = questions (empty_ctx ~is_admin:false ()) keeper_a in
  Alcotest.(check (list string)) "no guest output without operator authority" []
    (guest_outputs not_admin);
  Alcotest.(check bool) "no guest input without operator authority" false
    (asks_input not_admin)

let test_a_host_path_checks_both_ends_before_landing () =
  let ctx = empty_ctx ~operator_authority:true () in
  let paths =
    [ (FC.Out_connector_message, FC.In_connector_turn)
    ; (FC.Out_connector_answer { review = None }, FC.In_connector_reply)
    ; (FC.Out_tool_input { judge = None }, FC.In_tool_run) ]
  in
  let settles owner port target input =
    let source = Board.Drag_cable_from_jack { FC.owner; port } in
    let destination = Board.Snap_in_jack { FC.target; port = input } in
    Result.is_ok (lands ~ctx source destination)
  in
  List.iter
    (fun (out, accepted) ->
      Alcotest.(check bool) "pair on the same Keeper" true
        (settles keeper_a out keeper_a accepted);
      Alcotest.(check bool) "same ports on different Keepers" false
        (settles keeper_a out (keeper "b") accepted);
      Alcotest.(check bool) "no host output into the inbox" false
        (settles keeper_a out keeper_a FC.In_keeper_inbox);
      Alcotest.(check bool) "no ordinary event into a host input" false
        (settles keeper_a FC.Out_task_created keeper_a accepted);
      List.iter
        (fun (_, input) ->
          if not (FC.equal_in_port accepted input) then
            Alcotest.(check bool) "different path on the same Keeper" false
              (settles keeper_a out keeper_a input))
        paths)
    paths;
  let request = from_jack "keeper:a.out.connector_message" in
  refused "a group with a choice of quorum is no connector turn"
    ~expected:no_ports (lands ~ctx request (on_card (group "builders")));
  let original = cable "request" "keeper:a.out.connector_message" "keeper:a.in.connector_turn" in
  let ctx = { ctx with cables = [ original ] } in
  List.iter
    (fun subject ->
      refused "no intermediate module on a request" ~expected:no_ports
        (lands ~ctx subject (on_cable original.id)))
    [ bound (group "builders"); template Board.Tpl_utility_gate ]

let () =
  let case name test = Alcotest.test_case name `Quick test in
  Alcotest.run "patchbay_drop"
    [
      ( "where a drag may land",
        [
          case "targets it may not land on" test_targets_a_drag_may_not_land_on;
          case "a second cable between the same jacks"
            test_a_second_cable_between_the_same_jacks;
          case "a patch that cannot be laid out" test_a_patch_that_cannot_be_laid_out;
          case "a schedule's targets" test_schedule_targets;
        ] );
      ( "drops that ask nothing",
        [
          case "a bound module" test_a_bound_module_lands_at_once;
          case "a cable between two jacks" test_a_plain_cable_lands_at_once;
        ] );
      ( "drops that ask",
        [
          case "a template asks what it is" test_a_template_asks_what_it_is;
          case "a group card asks which input" test_a_group_card_asks_which_input;
          case "operator authority is confirmed" test_operator_authority;
          case "a loop asks how it wakes" test_a_loop_asks_how_it_wakes;
          case "a tool offers the outcomes it has" test_tool_results_and_saved_wires;
          case "a schedule comes from the visible catalog"
            test_a_schedule_comes_from_the_visible_catalog;
        ] );
      ( "modules spliced into a cable",
        [
          case "a gate and a switch" test_utilities_in_a_cable;
          case "a splice that closes a loop" test_a_splice_that_closes_a_loop;
          case "a group takes each port's default"
            test_a_spliced_group_takes_each_ports_default;
          case "a template asks its output" test_a_spliced_template_asks_its_output;
          case "a Keeper takes its inbox" test_a_spliced_keeper_takes_its_inbox;
        ] );
      ( "walks and host paths",
        [
          case "a host path checks both ends before landing"
            test_a_host_path_checks_both_ends_before_landing;
          case "a walk is wired on the stages" test_a_walk_is_wired_on_the_stages;
          case "a guest path is wired on the stages"
            test_a_guest_path_is_wired_on_the_stages;
          case "guest jacks are offered on the Keeper's own cable"
            test_guest_jacks_are_offered_on_the_keepers_own_cable;
        ] );
    ]

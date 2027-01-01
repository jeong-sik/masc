(* Exercise the login route and compare its prediction with a separate,
   explicitly published patch in a disposable account installation. *)
open Test_server_login_http_fixture
module Plan = Test_server_login_http_patch_plan
module Passages = Masc.Patchbay_passage_store
module U = Yojson.Safe.Util

let results (response : reply) =
  if response.status <> 200 then Alcotest.fail response.body;
  let body = Yojson.Safe.from_string response.body in
  match U.member "sample" body with
  | `Null -> Alcotest.fail response.body
  | sample -> sample, U.member "without_goal" body

let paths sample =
  U.member "effects" sample |> U.to_list |> List.map (fun decision ->
    U.member "kind" decision |> U.to_string,
    U.member "cables" decision |> U.to_list |> List.map U.to_string |> List.sort String.compare)
  |> List.sort Stdlib.compare

let check_paths = Alcotest.(check (list (pair string (list string))))

let check_skips label expected sample =
  let actual = match U.member "skipped" sample with
    | `Null -> []
    | rows -> List.map (fun item ->
        U.member "cable" item |> U.to_string, U.member "reason" item |> U.to_string)
        (U.to_list rows)
  in
  Alcotest.(check (list (pair string string))) label
    (List.sort Stdlib.compare expected) (List.sort Stdlib.compare actual)

let add_team ~base_path router writer keeper =
  let module M = Test_server_login_http_mcp in
  Alcotest.(check string) "second personal Keeper" "false"
    (fst (M.tool_answer router writer "masc_my_keeper_create"
      ~arguments:(`Assoc ["keeper_id", `String "peer"])));
  let team = snd (M.tool_answer router writer "masc_my_keepers")
    |> Yojson.Safe.from_string |> U.member "keepers" |> U.to_list
    |> List.map (fun item -> U.member "engine_name" item |> U.to_string) in
  let root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  let groups = Filename.concat root "groups" in
  Fs_compat.mkdir_p groups;
  Fs_compat.save_file (Filename.concat groups "review.toml")
    "[group]\nname = \"Review\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  List.iter (fun name ->
    Fs_compat.save_file (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path name)
      (Printf.sprintf "[keeper]\nname = %S\ngroup = \"review\"\ninstructions = \"review\"\n" name)) team;
  match List.filter (fun name -> not (String.equal name keeper)) team with
  | [peer] -> peer
  | [] | _ :: _ :: _ -> Alcotest.fail "expected the two registered Keepers"

(* Feed the same Task changes to the real outbox preparer and to rehearsal.
   Reading the owner from the prepared row keeps this test independent of
   the rule in the sample builder. We never commit the row or dispatch it. *)
let task_changes agent_name =
  let open Masc_domain in
  let at = "2026-12-01T00:00:00Z" in
  let task_id = "trial" and verification_id = "trial-review" in
  let authority = Human_operator {operator_id = "operator"} in
  let created : task = {
    id = task_id; title = "Trial"; description = ""; task_status = Todo;
    priority = 1; files = []; created_at = at; created_by = Some agent_name;
    predecessor_task_id = None; contract = None; execution_links = no_execution_links;
    released_rejection_verification_id = None;
    handoff_context = None; cycle_count = 0; flaw_rejections = [] } in
  let claimed = Claimed {assignee = agent_name; claimed_at = at} in
  let running = InProgress {assignee = agent_name; started_at = at} in
  let submitted = AwaitingVerification {assignee = agent_name; started_at = at;
                                        submitted_at = at; verification_id} in
  let finished = Done {assignee = agent_name; completed_at = at; notes = None} in
  let cancelled = Cancelled {cancelled_by = agent_name; cancelled_at = at; reason = None} in
  let move ?authority action from_status to_status =
    Workspace_hooks.Transition (Task_moved {task_id; agent_name; action; from_status; to_status;
      notes = None; reason = None; handoff = None; duration_ms = None; authority})
  in
  let verdict outcome = Workspace_hooks.Decision {
    task_id; verification_id; authority; producer = agent_name; outcome; details = [] } in
  [ Workspace_hooks.Creation {task = created; goal_id = None};
    move Claim Todo claimed; move Start claimed running;
    move Submit_for_verification running submitted; move ~authority Done_action submitted finished;
    move Cancel running cancelled; move Release claimed Todo;
    verdict Decided_approval; verdict Decided_rejection ]

let editor_rehearsal () =
  Plan.with_person ~model:false (fun t router me csrf ->
    with_zone_published t @@ fun () ->
    let writer = pat_with router me ~csrf Plan.editing in
    let keeper = Test_server_login_http_mcp.make_the_keeper router writer in
    let config = Masc.Workspace.default_config t.base in
    let goal = "launch" in
    ignore (get_ok (Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "test")
      ~id:goal ~title:goal
      ~measure:(Goal_measure.done_when ~condition:(get_ok (Goal_measure.make_label "ready")))
      ~procedure:"read the launch report" ()));
    let task = "domain:tasks.out.task_submitted" in
    let cable ?(extra="") ?(exclude=false) id from =
      Printf.sprintf {|[[cables]]
id = "%s"
from = "%s"
to = "keeper:%s.in.inbox"
wake = "carry"
exclude_actor = %b
%s
|} id from keeper exclude extra
    in
    let content =
      cable "route" task ~extra:{|when = "goal:launch"
gate = "goal_phase:launch=executing"|} ^
      cable "fallback" task ~extra:{|when = "goal:launch"
gate = "not(goal_phase:launch=executing)"|}
    in
    let document enabled =
      Printf.sprintf "[patch]\nname = \"Release\"\nenabled = %b\n" enabled ^ content in
    let run ?(browser=fresh_browser ()) ?(headers=Plan.bearer writer) ?(revision=`Null)
        ?(goal_id=`Null) ?(actor=`Null) ?producer ?tool ?(extra=[]) from text =
      let work = match producer with None -> [] | Some name -> ["producer", `String name] in
      let tools = match tool with None -> [] | Some name -> ["tool_name", `String name] in
      let body = Yojson.Safe.to_string (`Assoc ([
        "patch_id", `String Plan.patch_id; "draft_toml", `String text; "expected_revision", revision;
        "sample", `Assoc (tools @ work @ ["from", `String from; "actor", actor; "goal_id", goal_id])
      ] @ extra)) in
      send browser router ~meth:"POST" ~path:Server_patch_plan_http.rehearse_path ~headers ~body
    in
    let request = document false in
    let status = Alcotest.(check int) in
    let compare_saved = ["compare_saved", `Bool true] in
    let compare_paths ?(revision=`Null) from draft ~before ~after =
      let response = run ~revision ~extra:compare_saved ~goal_id:(`String goal) from draft in
      if response.status <> 200 then Alcotest.fail response.body;
      let body = Yojson.Safe.from_string response.body in
      check_paths "same event in the saved version" before (paths (U.member "before" body));
      check_paths "same event in the draft" after (paths (U.member "sample" body))
    in
    status "requires login" 401 (run ~headers:[] task request).status;
    status "a browser must supply CSRF" 403 (run ~browser:me ~headers:[] task request).status;
    status "the editor account is pinned" 403
      (run ~browser:me ~headers:(("X-Masc-Expected-User-Id", "different") :: changing ~csrf ()) task request).status;
    let read = pat_with router me ~csrf (Plan.effects [Read_state]) in
    status "requires the patch editor" 403 (run ~headers:(Plan.bearer read) task request).status;
    status "comparison requires editing rights" 403
      (run ~headers:(Plan.bearer read) ~extra:compare_saved task request).status;
    status "comparison cannot supply a forged predecessor" 400
      (run ~extra:(("before", `String request) :: compare_saved) task request).status;
    status "cannot request a model turn" 400 (run ~extra:["runtime_id", `String Plan.runtime] task request).status;
    status "unwired event" 400 (run "domain:tasks.out.task_done" request).status;
    status "unavailable goal" 400 (run ~goal_id:(`String "unknown") task request).status;
    let linked_submission, plain = results (run ~goal_id:(`String goal) task request) in
    check_paths "one path opens, its complement shuts"
      ["gate_shut", ["fallback"]; "wake", ["route"]] (paths linked_submission);
    check_paths "removing only the Goal removes both paths" [] (paths plain);
    check_skips "gate decisions are effects, not skips" [] linked_submission;
    check_skips "both goal filters stop before the gate"
      ["route", "goal_mismatch"; "fallback", "goal_mismatch"] plain;
    compare_paths task request ~before:[] ~after:(paths linked_submission);
    let approval_routes =
      cable ~extra:{|gate = "approval_clear"|} "yes" task ^
      cable ~extra:{|gate = "not(approval_clear)"|} "no" task in
    let both, unpaired = results (run task (Plan.draft ^ approval_routes)) in
    check_paths "an unread condition takes neither path"
      ["gate_unread", ["no"]; "gate_unread", ["yes"]] (paths both);
    Alcotest.(check bool) "no invented comparison without a Goal" true (unpaired = `Null);
    let operator = Plan.draft ^ "operator_authority = true\n" ^ approval_routes in
    status "the narrower credential cannot use an operator draft" 403 (run task operator).status;
    check_paths "the operator sees the empty approval queue"
      ["gate_shut", ["no"]; "wake", ["yes"]]
      (paths (fst (results (run ~browser:me ~headers:(changing ~csrf ()) task operator))));
    let rejected = "domain:verifier.out.verdict_rejected" in
    let stopped = "domain:verifier.out.verdict_stopped" in
    let review = Plan.draft ^ cable "fix" rejected ^ cable "notify" stopped in
    check_paths "a normal rejection only requests a fix" ["wake", ["fix"]]
      (paths (fst (results (run rejected review))));
    check_paths "one wake for the two routes of a stopped rejection" ["wake", ["fix"; "notify"]]
      (paths (fst (results (run stopped review))));
    let split = Plan.draft ^ {|
[[utilities]]
id = "decision"
kind = "switch"
branches = ["ok=verdict:approved", "fix=verdict:rejected"]
[[cables]]
id = "input"
from = "domain:verifier.out.all"
to = "utility:decision.in.trigger"
when = "goal:launch"
|} ^ cable "integrate" "utility:decision.out.branch:ok"
   ^ cable "revise" "utility:decision.out.branch:fix"
   ^ cable ~extra:{|when = "goal:launch"|} "notify" stopped in
    let check_decision source expected other branches =
      let matched, unrelated = results (run ~goal_id:(`String goal) source split) in
      check_paths "the selected branch and any other alert" ["forward", ["input"]; "wake", expected] (paths matched);
      check_skips "only branches the switch actually tested" [other, "branch_mismatch"] matched;
      check_paths "a Switch input keeps its Goal filter" [] (paths unrelated);
      check_skips "a stopped input did not evaluate either branch"
        (List.map (fun id -> id, "goal_mismatch") branches) unrelated
    in
    check_decision "domain:verifier.out.verdict_approved" ["integrate"] "revise" ["input"];
    check_decision rejected ["revise"] "integrate" ["input"];
    check_decision stopped ["notify"; "revise"] "integrate" ["input"; "notify"];
    let work suffix =
      let from = "keeper:" ^ keeper ^ ".out." ^ suffix in
      let patch = Plan.draft ^ cable ~exclude:true "own" from in
      status "must identify the worker" 400 (run from patch).status;
      let sample, control = results (run ~actor:(`String keeper) ~goal_id:(`String goal) from patch) in
      check_paths "both events use the same worker" (paths sample) (paths control);
      paths sample
    in
    check_paths "the submitter is excluded" [] (work "task_submitted");
    check_paths "the producer is not the verdict author" ["wake", ["own"]] (work "verdict_approved");
    let approved = "domain:verifier.out.verdict_approved" in
    let parallel = Plan.draft ^ cable ~exclude:true "general" approved
      ^ cable ~exclude:true "personal" ("keeper:" ^ keeper ^ ".out.verdict_approved") in
    check_paths "an unspecified producer rings the workspace alone" ["wake", ["general"]]
      (paths (fst (results (run approved parallel))));
    let primary, control = results (run ~producer:keeper ~goal_id:(`String goal) approved parallel) in
    check_paths "the same verdict is also heard by its producer" ["wake", ["general"; "personal"]] (paths primary);
    check_paths "both trials keep the producer" (paths primary) (paths control);
    status "a Keeper cannot decide a verdict" 400
      (run ~actor:(`String keeper) approved parallel).status;
    status "a producer cannot be passed as the verdict authority" 400
      (run ~producer:keeper ~actor:(`String keeper) approved parallel).status;
    status "unknown producer" 400 (run ~producer:"unknown" approved parallel).status;
    status "a task cannot have a verdict producer" 400 (run ~producer:keeper task request).status;
    let verified = Plan.draft ^ cable ~extra:{|when = "has_ref:verification"|} "receipt" task in
    check_paths "a submission includes its verification receipt" ["wake", ["receipt"]]
      (paths (fst (results (run task verified))));
    let approval = "keeper:" ^ keeper ^ ".out.approval_requested" in
    check_paths "a tool approval is only an event" ["wake", ["audit"]]
      (paths (fst (results (run approval (Plan.draft ^ cable "audit" approval)))));
    let module M = Test_server_login_http_mcp in
    let tool = match M.strings_of "tools" (M.jacks_read router writer ()) with
      | name :: _ -> name
      | [] -> Alcotest.fail "no offered tool for the approval example"
    in
    let approval_draft =
      Plan.draft ^ cable "audit" approval ~extra:(Printf.sprintf {|when = "tool:%s"|} tool)
      ^ cable "launch" approval ~extra:{|when = "goal:launch"|}
      ^ cable "work" approval ~extra:{|when = "has_ref:task"|}
    in
    let linked_approval, control = results (run ~tool ~goal_id:(`String goal) approval approval_draft) in
    Alcotest.(check string) "reports the requested tool" tool (U.member "tool_name" linked_approval |> U.to_string);
    check_paths "routing the request for launch coalesces three deliveries"
      ["wake", ["audit"; "launch"; "work"]] (paths linked_approval);
    check_paths "removing the goal preserves the very same tool and task"
      ["wake", ["audit"; "work"]] (paths control);
    check_skips "all three conditions match" [] linked_approval;
    check_skips "a task can exist without a goal" ["launch", "goal_mismatch"] control;
    let unbound = fst (results (run ~tool approval approval_draft)) in
    check_paths "a named request without a task only reaches the tool auditor"
      ["wake", ["audit"]] (paths unbound);
    check_skips "an absent task and a different goal are separate reasons"
      ["launch", "goal_mismatch"; "work", "reference_missing"] unbound;
    let virtual_tool = fst (results (run ~goal_id:(`String goal) approval approval_draft)) in
    check_skips "the virtual tool does not match this named tool" ["audit", "tool_mismatch"] virtual_tool;
    status "a keeper's own request cannot be sent as a different actor" 400
      (run ~actor:(`String keeper) approval approval_draft).status;
    status "an unknown approval tool is not visible" 400
      (run ~tool:"not-an-installed-tool" approval approval_draft).status;
    status "a submission cannot claim an approval tool" 400 (run ~tool task verified).status;
    (* No names leak from group delivery. A direct cable to the first
       Keeper and a group cable coalesce iff the group picked that Keeper. *)
    let peer = add_team ~base_path:t.base router writer keeper in
    let measured = "domain:goals.out.measured" in
    let watch_cable = cable "watch" measured ~extra:{|when = "group_goals:review"|} in
    let watch = Plan.draft ^ watch_cable in
    let rehearse () = fst (results (run ~goal_id:(`String goal) measured watch)) in
    let outside = rehearse () in
    check_paths "a group with no Goals sends no measurement" [] (paths outside);
    check_skips "the filter explains why" ["watch", "goal_mismatch"] outside;
    let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path:t.base in
    let id = get_ok (Patchbay_first_class.validate_slug "review") in
    let review_group = match get_ok (Keeper_group_config.load_one ~config_root ~id) with
      | Some group -> group
      | None -> Alcotest.fail "missing rehearsal group" in
    let set_goals goals =
      get_ok (Keeper_group_config.save_atomic ~config_root {review_group with goals}) in
    set_goals [goal];
    check_paths "the same personal draft follows the group's updated Goals"
      ["wake", ["watch"]] (paths (rehearse ()));
    set_goals [];
    check_paths "removing a Goal also changes the next rehearsal" [] (paths (rehearse ()));
    let team_request = "group:review.out.approval_requested" in
    let team_draft = Plan.draft ^ cable ~exclude:true "audit" team_request ~extra:{|when = "goal:launch"|} in
    status "a group approval requires the requester" 400 (run ~tool team_request team_draft).status;
    let by requester =
      results (run ~tool ~actor:(`String requester) ~goal_id:(`String goal) team_request team_draft)
    in
    let self, unlinked_self = by keeper in
    check_paths "requester and auditor are the same" [] (paths self);
    check_skips "actor exclusion stops the request" ["audit", "actor_excluded"] self;
    check_skips "actor exclusion runs before the failing goal filter"
      ["audit", "actor_excluded"] unlinked_self;
    let from_peer, no_goal = by peer in
    check_paths "another member's request reaches the auditor" ["wake", ["audit"]] (paths from_peer);
    check_paths "without the goal there is no secondary alert" [] (paths no_goal);
    check_skips "another requester's goal filter was actually tested" ["audit", "goal_mismatch"] no_goal;
    let private_and_team = team_draft ^ cable ~exclude:true "private" approval in
    let personal = fst (results (run ~tool approval private_and_team)) in
    check_skips "a personal rehearsal never reveals skips through group membership"
      ["private", "actor_excluded"] personal;
    let by_owner ?producer ?actor from =
      let routes = Plan.draft ^ cable "direct" from ^ Printf.sprintf {|
[[cables]]
id = "owner"
from = "%s"
to = "group:review.in.route_owner"
wake = "carry"
exclude_actor = false
|} from in
      let primary, other = results (run ?producer ?actor ~goal_id:(`String goal) from routes) in
      check_paths "removing the Goal keeps the same owner" (paths primary) (paths other);
      paths primary
    in
    let one = ["wake", ["direct"; "owner"]] and two = ["wake", ["direct"]; "wake", ["owner"]] in
    Fs_compat.mkdir_p (Patchbay_toml.patches_dir ~config_root);
    let compare agent_name change =
      let row = match Masc.Patchbay_kept_sources.prepare_patchbay_task_source config change with
        | Some (input, _) -> input
        | None -> Alcotest.fail "missing observed Task change"
      in
      let event = Patchbay_producer.of_task_work ~event_id:row.event_id ~task_id:row.task_id
        ~work:row.work ~actor:row.actor ~revision_digest:row.revision_digest
        ~submission_verification_id:row.submission_verification_id ~goals:(Goals_linked [goal]) in
      let envelope = Patchbay_producer.envelope event in
      let verify port =
        let from = Patchbay_first_class.out_jack_to_string {owner = envelope.source; port} in
        let expected = match row.owner with
          | Some owner when String.equal keeper owner -> one
          | Some owner when String.equal peer owner -> two
          | Some _ -> Alcotest.fail "a third Keeper owns this Task"
          | None -> by_owner from
        in
        let actual = match change with
          | Workspace_hooks.Decision _ -> by_owner ~producer:agent_name from
          | Creation _ | Transition _ -> by_owner ~actor:(`String agent_name) from
        in
        check_paths ("owner at commit and in rehearsal for " ^ from) expected actual
      in
      match Patchbay_signal.out_ports_of_fact envelope.fact with
      | [] ->
          (* Release has no dedicated output to rehearse. *)
          Alcotest.(check bool) "only release has no output" true
            (envelope.fact = Patchbay_signal.Task_transitioned Task_released);
          Alcotest.(check (option string)) "release clears ownership" None row.owner
      | ports -> List.iter verify ports
    in
    List.iter (fun name -> List.iter (compare name) (task_changes name)) [keeper; peer];
    let masc_root = Common.masc_dir_from_base_path ~base_path:t.base in
    let recorded () = get_ok (Passages.read ~masc_root ~now:(Unix.gettimeofday ())) in
    Alcotest.(check bool) "no passage was recorded" true ((recorded ()).oldest_at = None);
    Alcotest.(check bool) "no queued work" false (get_ok
      (Keeper_event_queue_persistence.durable_state_exists_result ~base_path:t.base ~keeper_name:keeper));
    Alcotest.(check bool) "no publication" false
      (Sys.file_exists (Patchbay_toml.patch_file_path ~config_root ~id:Plan.patch_id));
    let saved = Plan.save_patch router writer (document true ^ watch_cable) in
    status "an intervening save takes precedence" 409 (run task request).status;
    let checked, _ = results (run ~revision:(U.member "revision" saved)
      ~goal_id:(`String goal) task (document true)) in
    check_paths "rehearsing an existing revision" (paths linked_submission) (paths checked);
    let revision = U.member "revision" saved in
    (* Re-read the same stored revision after editing only the group.
       A save that widened the selector to any or froze its IDs would fail. *)
    compare_paths ~revision measured (document true) ~before:[] ~after:[];
    set_goals [goal];
    compare_paths ~revision measured (document true) ~before:["wake", ["watch"]] ~after:[];
    set_goals [];
    (* Keep the cable id and change its source. A removed source is still
       selectable; no wire may leak into the other version's decision. *)
    let rewired = Plan.draft ^ cable "route" rejected in
    compare_paths ~revision task rewired ~before:(paths linked_submission) ~after:[];
    compare_paths ~revision rejected rewired ~before:[] ~after:["wake", ["route"]];
    status "the old source is only available for comparison" 400
      (run ~revision task rewired).status;
    status "unwired on both sides" 400
      (run ~revision ~extra:compare_saved approved rewired).status;
    status "the comparison cannot ignore a concurrent save" 409
      (run ~revision:(`String (String.make 64 '0')) ~extra:compare_saved task rewired).status;
    Alcotest.(check bool) "comparison did not deliver" false (get_ok
      (Keeper_event_queue_persistence.durable_state_exists_result ~base_path:t.base ~keeper_name:keeper));
    Alcotest.(check bool) "comparison did not record the sample" true ((recorded ()).oldest_at = None);
    let emit event_id links =
      let envelope = Patchbay_producer.envelope (Task_moved {
        event_id; task_id = "release"; move = Submitted (Some "v1");
        goals = Goals_linked links; revision_digest = "v1"; actor = None;
      }) in
      ignore (Masc.Patchbay_routing.emit_trigger ~config envelope)
    in
    emit "outside" [];
    emit "inside" [goal];
    let queue = get_ok (Keeper_event_queue_persistence.load_result ~base_path:t.base ~keeper_name:keeper) in
    let rows = Keeper_event_queue.to_list queue |> List.filter_map (fun (stimulus : Keeper_event_queue.stimulus) ->
      Option.map (fun (event : Keeper_event_queue.patchbay_event) ->
        stimulus.post_id, event.pe_event_id) (Keeper_event_queue.patchbay_event stimulus))
    in
    let line = get_ok (Passages.cable_lines ~masc_root ~patch_id:Plan.patch_id ~cable_id:"route"
      ~now:(Unix.gettimeofday ()) ~limit:1) in
    match rows, line.newest with
    | [(id, "inside")], [passage] ->
        let delivered = match passage.outcome with
          | Patchbay_passage.Delivered {row_id} -> row_id
          | Already_held _ | Refused _ | Not_delivered _ -> None
        in
        Alcotest.(check string) "a real delivery for the linked event" "inside" passage.envelope.event_id;
        Alcotest.(check (option string)) "passage refers to that queue row" (Some id) delivered
    | _ -> Alcotest.fail "the isolated delivery disagreed with the rehearsal")

let suites = [
  "patch rehearsal", [
    Alcotest.test_case "paired Goal, two signals, no execution until explicitly saved" `Quick editor_rehearsal
  ]
]

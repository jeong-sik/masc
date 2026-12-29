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
        ?(goal_id=`Null) ?(actor=`Null) ?producer ?(extra=[]) from text =
      let work = match producer with None -> [] | Some name -> ["producer", `String name] in
      let body = Yojson.Safe.to_string (`Assoc ([
        "patch_id", `String Plan.patch_id; "draft_toml", `String text; "expected_revision", revision;
        "sample", `Assoc (work @ ["from", `String from; "actor", actor; "goal_id", goal_id])
      ] @ extra)) in
      send browser router ~meth:"POST" ~path:Server_patch_plan_http.rehearse_path ~headers ~body
    in
    let request = document false in
    let status = Alcotest.(check int) in
    status "requires login" 401 (run ~headers:[] task request).status;
    status "a browser must supply CSRF" 403 (run ~browser:me ~headers:[] task request).status;
    status "the editor account is pinned" 403
      (run ~browser:me ~headers:(("X-Masc-Expected-User-Id", "different") :: changing ~csrf ()) task request).status;
    let read = pat_with router me ~csrf (Plan.effects [Read_state]) in
    status "requires the patch editor" 403 (run ~headers:(Plan.bearer read) task request).status;
    status "cannot request a model turn" 400 (run ~extra:["runtime_id", `String Plan.runtime] task request).status;
    status "unwired event" 400 (run "domain:tasks.out.task_done" request).status;
    status "unavailable goal" 400 (run ~goal_id:(`String "unknown") task request).status;
    let linked, plain = results (run ~goal_id:(`String goal) task request) in
    check_paths "one path opens, its complement shuts"
      ["gate_shut", ["fallback"]; "wake", ["route"]] (paths linked);
    check_paths "removing only the Goal removes both paths" [] (paths plain);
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
    let check_decision source expected =
      let matched, unrelated = results (run ~goal_id:(`String goal) source split) in
      check_paths "the selected branch and any other alert" ["forward", ["input"]; "wake", expected] (paths matched);
      check_paths "a Switch input keeps its Goal filter" [] (paths unrelated)
    in
    check_decision "domain:verifier.out.verdict_approved" ["integrate"];
    check_decision rejected ["revise"];
    check_decision stopped ["notify"; "revise"];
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
    let approval = "keeper:" ^ keeper ^ ".out.approval_requested" in
    check_paths "a tool approval is only an event" ["wake", ["audit"]]
      (paths (fst (results (run approval (Plan.draft ^ cable "audit" approval)))));
    (* No names leak from group delivery. A direct cable to the first
       Keeper and a group cable coalesce iff the group picked that Keeper. *)
    let peer = add_team ~base_path:t.base router writer keeper in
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
    check_paths "the verdict goes to the submitter" one (by_owner ~producer:keeper approved);
    check_paths "another submitter changes the recipient" two (by_owner ~producer:peer approved);
    check_paths "the move carries its new owner" one (by_owner ~actor:(`String keeper) task);
    check_paths "a different mover" two (by_owner ~actor:(`String peer) task);
    let creation name = by_owner ~actor:(`String name) "domain:tasks.out.task_created" in
    check_paths "a creator does not own the Task" (creation keeper) (creation peer);
    let masc_root = Common.masc_dir_from_base_path ~base_path:t.base in
    let recorded () = get_ok (Passages.read ~masc_root ~now:(Unix.gettimeofday ())) in
    Alcotest.(check bool) "no passage was recorded" true ((recorded ()).oldest_at = None);
    Alcotest.(check bool) "no queued work" false (get_ok
      (Keeper_event_queue_persistence.durable_state_exists_result ~base_path:t.base ~keeper_name:keeper));
    let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path:t.base in
    Alcotest.(check bool) "no publication" false
      (Sys.file_exists (Patchbay_toml.patch_file_path ~config_root ~id:Plan.patch_id));
    let saved = Plan.save_patch router writer (document true) in
    status "an intervening save takes precedence" 409 (run task request).status;
    let checked, _ = results (run ~revision:(U.member "revision" saved)
      ~goal_id:(`String goal) task (document true)) in
    check_paths "rehearsing an existing revision" (paths linked) (paths checked);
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

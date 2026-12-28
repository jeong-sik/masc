open Alcotest
open Masc
module VAT = Verification_authority_tools
let () = Mirage_crypto_rng_unix.use_default ()
(* These tests pin what the verification evidence reads from a post, not who is
   declared: every name with the shape of a Board identity stands for itself. *)
let every_name_declared =
  Recipient_lookup.make (fun candidate ->
    Ok
      (Result.to_option
         (Board.Agent_id.parse (Recipient_lookup.Candidate.to_string candidate))))
let require label = function Ok value -> value | Error _ -> fail label
let require_durable_deletion label = function
  | Ok Board.Durable_deletion -> ()
  | Ok (Board.Deletion_decision_pending detail) -> Alcotest.fail detail
  | Ok (Board.Deletion_persistence_pending detail) -> failf "%s: %s" label detail
  | Error error -> failf "%s: %s" label (Board.show_board_error error)
let with_fixture f = Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Masc_test_deps.init_unified_tool_registry ();
  let base = Filename.temp_dir "verification-collaboration-" "" in
  Masc_test_deps.with_workspace base @@ fun () ->
  Board.reset_global_for_test (); Board_dispatch.reset_for_test ();
  Fun.protect ~finally:(fun () ->
    Board.reset_global_for_test (); Board_dispatch.reset_for_test (); Fs_compat.remove_tree base)
    (fun () ->
      let config = Workspace.default_config base in
      ignore (Workspace.init config ~agent_name:(Some "producer"));
      Result.get_ok (Board_dispatch.init_jsonl
        ~base_path:(Env_config_core.base_path ())
        ~recipient_lookup:every_name_declared ());
      f config)
let call surface name args = VAT.dispatch surface ~name ~args
let read surface name args =
  match call surface name args with
  | Tool_result.Completed _ as result -> Yojson.Safe.from_string (Tool_result.message result)
  | result -> failf "source read failed: %s" (Tool_result.message result)
let denied surface name args code =
  match call surface name args with
  | Tool_result.Failed _ as result ->
    let expected_class = match code with
      | "verification_source_access_denied" -> Tool_result.Policy_rejection
      | "verification_source_storage_failed" -> Tool_result.Runtime_failure
      | _ -> Tool_result.Workflow_rejection in
    check bool "failure preserves its authority or storage classification" true
      (Tool_result.failure_class result = Some expected_class);
    check string "explicit source failure" code
      Yojson.Safe.Util.(Tool_result.message result |> Yojson.Safe.from_string |> member "code" |> to_string)
  | _ -> fail "source lookup unexpectedly succeeded"
let invalid_input surface name args =
  match call surface name args with
  | Tool_result.Failed _ as result ->
    check bool "invalid descriptor input is a workflow rejection" true
      (Tool_result.failure_class result = Some Tool_result.Workflow_rejection);
    check bool "input rejection explains the error" true
      (String.trim (Tool_result.message result) <> "")
  | _ -> fail "malformed source input unexpectedly succeeded"
let post ~author ~visibility ?origin ?meta_json ?(post_kind=Board.System_post) content =
  match Board_dispatch.create_post ~author ~content ~post_kind
    ~visibility ~ttl_hours:0 ?origin ?meta_json () with
  | Ok post -> post
  | Error error -> failf "post: %s" (Board.Post_publication_failure.to_string error)
let post_args (post : Board.post) = `Assoc ["post_id", `String (Board.Post_id.to_string post.id)]

module Store = Workspace_verification_store
module Evidence = Verification_collaboration_evidence
let board_ref (post : Board.post) = "board:" ^ Board.Post_id.to_string post.Board.id
let capture config authority references =
  Evidence.capture ~config ~authority ~references |> require "capture submission"
let surfaces config references =
  let task = VAT.create ~config ~producer:"producer"
    ~submitted_evidence:(capture config (Evidence.Task_producer "producer") references)
    |> require "Task snapshot surface" in
  let goal = VAT.create_goal_proof ~config
    ~submitted_evidence:(capture config Evidence.Goal_workspace references)
    |> require "Goal snapshot surface" in
  task, goal
let restored items =
  let bytes = Yojson.Safe.to_string (`List (List.map Store.submitted_evidence_item_to_yojson items)) in
  match Yojson.Safe.from_string bytes with
  | `List rows -> List.map (fun row -> Store.submitted_evidence_item_of_yojson row |> require "persisted item") rows
  | _ -> fail "snapshot array"

let new_task config ~title ~description =
  ignore (Masc_test_deps.add_task config ~title ~priority:1 ~description);
  let backlog = Workspace.read_backlog_r config |> require "primary backlog" in
  List.find (fun (task : Masc_domain.task) -> task.title = title) backlog.tasks

let task_args id = `Assoc ["task_ids", `List [`String id]]

(* Reads what the producer submits and writes its request, as a submission
   does. *)
let submit_request config (task : Masc_domain.task) ~verification_id evidence_refs =
  let open Result.Syntax in
  let* write_request = Verification_protocol.prepare_submit_request ~config ~task_id:task.id
    ~assignee:"producer" ~verification_id
    ~claim:(Masc_domain.Completion_evidence {evidence_refs}) in
  write_request ~task

let test_task_sources_preserve_committed_state () = with_fixture (fun config ->
  let open Yojson.Safe.Util in
  let prior = new_task config ~title:"Prior approval" ~description:"Produce the first increment" in
  List.iter (fun action -> match Workspace.transition_task_r config ~agent_name:"producer"
    ~task_id:prior.id ~action ~notes:"First increment evidence"
    ~prepare_verification_request:(Verification_protocol.prepare_submit_request ~config) () with
    | Ok _ -> ()
    | Error error -> failf "prior %s: %s" (Masc_domain.task_action_to_string action)
        (Masc_error.to_string error))
    [Masc_domain.Claim; Masc_domain.Start; Masc_domain.Submit_for_verification];
  let pending = Workspace.read_backlog_r config |> require "pending primary" in
  let row = List.find (fun (task : Masc_domain.task) -> task.id = prior.id) pending.tasks in
  let verification_id = match row.task_status with
    | Masc_domain.AwaitingVerification {verification_id; _} -> verification_id
    | _ -> fail "prior Task did not await verification" in
  let reference = "task:" ^ prior.id in
  let pending_task, pending_goal = surfaces config [reference] in
  ignore (Workspace.commit_verdict_r config
    ~authority:(Masc_domain.Human_operator {operator_id="fixture-operator"})
    ~verdict:Masc_domain.Verdict_approved ~task_id:prior.id ~verification_id
    ~notes:"Independent first-increment approval" () |> require "prior verdict commit");
  List.iter (fun surface ->
    let source = read surface "keeper_tasks_list" (task_args prior.id) in
    check string "later approval cannot change the pending snapshot" "awaiting_verification"
      (source |> member "task" |> member "status" |> to_string);
    check string "pending request identity remains exact" verification_id
      (source |> member "task" |> member "verification_id" |> to_string)) [pending_task;pending_goal];
  let next = new_task config ~title:"Next increment" ~description:"Use prior approval evidence" in
  check bool "goalless Task remains valid" true (Option.is_none next.contract);
  let primary = Workspace.read_backlog_r config |> require "multi-Task primary" in
  let batched = capture config Evidence.Goal_workspace [reference; "task:" ^ next.id] in
  let batched_surface = VAT.create_goal_proof ~config ~submitted_evidence:batched
    |> require "multi-Task source surface" in
  List.iter (fun id ->
    let source = read batched_surface "keeper_tasks_list" (task_args id) in
    check int "one batch retains one primary revision" primary.version
      (source |> member "backlog_version" |> to_int);
    check string "one batch retains one primary timestamp" primary.last_updated
      (source |> member "backlog_last_updated" |> to_string)) [prior.id;next.id];
  submit_request config next ~verification_id:"next-with-prior-source" [reference]
    |> require "next submission";
  let request = Verification.load_request config.base_path "next-with-prior-source" |> require "next request" in
  let items = match member "submitted_evidence" request.output with
    | `List rows -> List.map (fun row -> Store.submitted_evidence_item_of_yojson row |> require "Task evidence decode") rows
    | _ -> fail "Task source was not captured" in
  let task_surface = VAT.create ~config ~producer:"producer" ~submitted_evidence:(restored items)
    |> require "Task source surface" in
  let schema = List.find (fun (schema : Types_core.tool_schema) -> schema.name="keeper_tasks_list")
    (VAT.schemas task_surface) in
  check (list string) "Task source requires exact ids" ["task_ids"]
    (schema.input_schema |> member "required" |> to_list |> List.map to_string);
  check (list string) "Task source has no live listing filters" ["cursor";"task_ids"]
    (schema.input_schema |> member "properties" |> keys);
  let goal, _, _ = Goal_store.upsert_goal_with_events ~actor:(Goal_event_row.Person "test") config ~title:"Ordered increments" ~measure:(Goal_measure_fixture.done_when "1") ~procedure:"source" ()
    |> require "Goal" in
  let ctx : Tool_workspace.context = {config;agent_name="producer"} in
  let result = Masc_test_deps.dispatch_workspace_as_person ctx ~name:"masc_goal_transition"
    ~args:(`Assoc ["goal_id",`String goal.id;"action",`String "request_complete";
      "evidence_refs",`List [`String reference]]) |> Option.get in
  (match result with Tool_result.Completed _ -> () | _ -> fail (Tool_result.message result));
  let record = Goal_verification.get_record_authoritative config ~goal_id:goal.id
    |> require "Goal source record" |> Option.get in
  let goal_surface = VAT.create_goal_proof ~config ~submitted_evidence:(restored record.submitted_evidence)
    |> require "Goal source surface" in
  let committed = Workspace.read_backlog_r config |> require "committed primary" in
  let original = List.find (fun (task : Masc_domain.task) -> task.id = prior.id) committed.tasks in
  let original_json = Masc_domain.task_to_yojson original in
  List.iter (fun surface ->
    let source = read surface "keeper_tasks_list" (task_args prior.id) in
    check bool "full committed state, time and notes preserved" true (member "task" source = original_json);
    check int "primary revision retained" committed.version (source |> member "backlog_version" |> to_int);
    check string "primary display timestamp retained" committed.last_updated
      (source |> member "backlog_last_updated" |> to_string);
    denied surface "keeper_tasks_list" (task_args next.id) "verification_source_access_denied";
    invalid_input surface "keeper_tasks_list" (`Assoc []);
    invalid_input surface "keeper_tasks_list" (`Assoc ["task_ids",`List [`String prior.id;`String next.id]]);
    invalid_input surface "keeper_tasks_list" (`Assoc ["task_ids",`List [`String prior.id];"status",`String "done"]))
    [task_surface;goal_surface];
  let changed = {committed with tasks=List.map (fun (task : Masc_domain.task) ->
    if task.id=prior.id then {task with title="Changed after submission"} else task) committed.tasks} in
  Workspace.write_backlog config changed;
  ignore (Workspace.delete_task_r config ~task_id:prior.id |> require "delete live prior Task");
  List.iter (fun surface ->
    let source = read surface "keeper_tasks_list" (task_args prior.id) in
    check bool "edit and deletion cannot replace submitted state" true (member "task" source=original_json))
    [task_surface;goal_surface])

let test_task_source_failure_boundaries () = with_fixture (fun config ->
  let task = new_task config ~title:"Task source integrity" ~description:"Original body" in
  let reference = "task:" ^ task.id in
  let items = capture config (Evidence.Task_producer "producer") [reference] in
  let wrong_id = "another-task" in
  let wrong = List.map (function
    | Store.Evidence_collaboration {content;sha256;_} ->
      Store.Evidence_collaboration {reference="task:" ^ wrong_id;content;sha256}
    | item -> item) items in
  let surface = VAT.create ~config ~producer:"producer" ~submitted_evidence:wrong |> require "wrong identity surface" in
  denied surface "keeper_tasks_list" (task_args wrong_id) "verification_source_storage_failed";
  (match Evidence.capture ~config ~authority:Evidence.Goal_workspace ~references:["task:absent"] with
   | Error { cause = Evidence.Source_unavailable _; source_reference = Some "task:absent" } -> ()
   | Ok _ | Error _ -> fail "unknown Task did not identify the failed read");
  let primary_rows = Workspace.read_backlog_r config |> require "original primary" in
  Workspace.write_backlog config {primary_rows with tasks=task :: primary_rows.tasks};
  (match Evidence.capture ~config ~authority:Evidence.Goal_workspace ~references:[reference] with
   | Error { cause = Evidence.Storage_failed _; source_reference } ->
     check (option string) "duplicate identity names that Task" (Some reference) source_reference
   | Ok _ | Error _ -> fail "ambiguous duplicate Task identity became evidence");
  let duplicated = Workspace.read_backlog_r config |> require "duplicated primary" in
  Workspace.write_backlog config {duplicated with tasks=primary_rows.tasks};
  let primary = Workspace_backlog.backlog_path config in
  let recovery = Workspace_backlog.backlog_recovery_path config in
  check bool "valid recovery exists before damage" true (Sys.file_exists recovery);
  Fs_compat.save_file_atomic primary "{broken" |> require "damage primary for recovery control";
  (match Evidence.capture ~config ~authority:Evidence.Goal_workspace ~references:[reference] with
   | Error ({ cause = Evidence.Storage_failed _; source_reference = None } as failure) ->
     let response = Yojson.Safe.from_string (Evidence.capture_error_to_string failure) in
     check bool "shared backlog failure names no single Task" false
       (List.mem_assoc "reference" (Yojson.Safe.Util.to_assoc response))
   | Ok _ | Error _ -> fail "unreadable primary was not reported as a shared failure");
  (match Workspace.read_backlog_observation_r config with
   | Ok _ -> () | Error _ -> fail "negative control lost the valid recovery copy"))

let test_submission_freezes_sources () = with_fixture (fun config ->
  let p = post ~author:"producer" ~visibility:Board.Internal "Original objection" in
  let id = Board.Post_id.to_string p.id in
  let comment = Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id:id ~author:"peer" ~content:"Original criticism"
    ~ttl_hours:0 () |> require "original comment" in
  let task, goal = surfaces config [board_ref p] in
  let original = read task "masc_board_post_get" (post_args p) in
  ignore (Board_dispatch.update_post ~post_id:id ~editor:"producer" ~content:"Rewritten claim"
    ~new_author:"peer" () |> require "rewrite and transfer");
  let later = Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator
      ~post_id:id ~author:"peer" ~content:"Later friendly comment" ~ttl_hours:0 ()
      |> require "later comment" in
  List.iter (fun surface ->
    check bool "post and comments are submission bytes" true
      (read surface "masc_board_post_get" (post_args p) = original)) [task;goal];
  check bool "only original criticism is visible" true
    (Yojson.Safe.Util.member "comments" original = `List [Board.comment_to_yojson comment]);
  (* The cursor inputs page the submitted thread, not the live one: the later
     comment is not after the snapshot's newest, and it is not among the
     newest either. *)
  let comment_id = Board.Comment_id.to_string comment.Board.id in
  List.iter (fun surface ->
    let open Yojson.Safe.Util in
    let exact key = `Assoc ["post_id", `String id; "comment_id", `String key] in
    let chosen = read surface "masc_board_post_get" (exact comment_id) in
    check bool "an exact read returns the submitted comment" true
      (member "comments" chosen = `List [Board.comment_to_yojson comment]);
    invalid_input surface "masc_board_post_get" (exact (Board.Comment_id.to_string later.Board.id));
    let after = read surface "masc_board_post_get"
      (`Assoc ["post_id", `String id; "after_comment_id", `String comment_id]) in
    check bool "nothing follows the snapshot's newest comment" true
      (member "comments" after = `List []);
    check bool "the empty page starts right after that comment" true
      (after |> member "pagination" |> member "offset" = `Int 1);
    let newest = read surface "masc_board_post_get"
      (`Assoc ["post_id", `String id; "comment_tail", `Int 5]) in
    check bool "the newest comments are the snapshot's" true
      (member "comments" newest = `List [Board.comment_to_yojson comment])) [task; goal];
  let empty = VAT.create_goal_proof ~config ~submitted_evidence:[] |> require "other request" in
  denied empty "masc_board_post_get" (post_args p) "verification_source_access_denied")

let test_capture_failures_and_corruption () = with_fixture (fun config ->
  let p = post ~author:"producer" ~visibility:Board.Direct ~post_kind:Board.Human_post "@recipient Private original" in
  let require_error label = function Error _ -> () | Ok _ -> fail label in
  Evidence.capture ~config ~authority:Evidence.Goal_workspace ~references:[board_ref p]
    |> require_error "Goal captured private source";
  Evidence.capture ~config ~authority:(Evidence.Task_producer "peer") ~references:[board_ref p]
    |> require_error "other producer captured private source";
  let recipient_items =
    capture config (Evidence.Task_producer "recipient") [board_ref p] |> restored in
  check int "a recorded recipient may submit its Direct source" 1
    (List.length recipient_items);
  Evidence.capture ~config ~authority:Evidence.Goal_workspace ~references:["board:absent"]
    |> require_error "missing source captured";
  let items = capture config (Evidence.Task_producer "producer") [board_ref p] |> restored in
  let item_json = List.hd items |> Store.submitted_evidence_item_to_yojson in
  (match Store.submitted_evidence_item_of_yojson item_json with
   | Ok (Store.Evidence_collaboration _) -> ()
   | _ -> fail "submitted collaboration item did not round-trip");
  let metadata = List.hd items |> Store.submitted_evidence_item_metadata_to_yojson in
  check bool "metadata does not carry full source body" true
    (Yojson.Safe.Util.member "content" metadata = `Null);
  (* Both summaries name the capture by its reference; the digest is a member
     of the durable record alone (#49650). *)
  let members = function
    | `Assoc fields -> List.sort String.compare (List.map fst fields)
    | _ -> fail "evidence item is not an object" in
  let summary_members = List.sort String.compare ["kind"; "reference"; "bytes"; "content_omitted"] in
  check (list string) "metadata summary members" summary_members (members metadata);
  let transport =
    Store.submitted_evidence_access_transport_to_yojson
      (Store.Evidence_available
         { request = { Store.id = "vr-1"; task_id = "task-1"; worker = "producer"; created_at = 0. }
         ; items }) in
  (match Yojson.Safe.Util.member "items" transport with
   | `List [transported] ->
     check (list string) "transport summary members" summary_members (members transported)
   | _ -> fail "transport carries one item");
  check bool "durable record keeps the digest" true
    (List.mem "sha256" (members item_json));
  let task = VAT.create ~config ~producer:"producer" ~submitted_evidence:items |> require "restored surface" in
  ignore (read task "masc_board_post_get" (post_args p));
  let item = List.hd items |> Store.submitted_evidence_item_to_yojson in
  let corrupt = match item with `Assoc fields ->
    `Assoc (("content", `String "{}") :: List.remove_assoc "content" fields) | _ -> fail "item" in
  Store.submitted_evidence_item_of_yojson corrupt |> require_error "changed snapshot digest accepted";
  List.iter (fun input -> invalid_input task "masc_board_post_get" input)
    [`Assoc ["post_id", `String (Board.Post_id.to_string p.id); "comment_limit", `Null];
     `Assoc ["post_id", `String (Board.Post_id.to_string p.id); "comment_offset", `Int (-1)];
     (* The snapshot has no comments, so offset 1 names nothing; it is refused
        rather than answered with an empty page that reads like lost comments. *)
     `Assoc ["post_id", `String (Board.Post_id.to_string p.id); "comment_offset", `Int 1];
     (* No comment of the empty snapshot has this id. *)
     `Assoc ["post_id", `String (Board.Post_id.to_string p.id);
             "after_comment_id", `String ("c-" ^ String.make 32 '0')];
     `Assoc ["post_id", `String (Board.Post_id.to_string p.id);
             "comment_tail", `Int 1; "comment_offset", `Int 0]];
  let store = Board_dispatch.backend () in
  let path = Board.persist_path store in
  Out_channel.with_open_gen [Open_wronly; Open_append; Open_binary] 0o600 path
    (fun out -> output_string out "{invalid-post-source\n");
  Alcotest.(check bool) "actual malformed posts source fails reload" true
    (Result.is_error (Masc_board_handlers.Board_votes_json.load_persisted_posts store));
  Evidence.capture ~config ~authority:(Evidence.Task_producer "producer") ~references:[board_ref p]
    |> require_error "corrupt source captured";
  ignore (read task "masc_board_post_get" (post_args p)))

let test_goal_request_refuses_one_source () = with_fixture (fun config ->
  let shared = post ~author:"peer" ~visibility:Board.Internal "Shared source" in
  let restricted = post ~author:"peer" ~visibility:Board.Direct ~post_kind:Board.Human_post
    "@recipient Private body 78a6f" in
  let goal, _, _ =
    Goal_store.upsert_goal_with_events ~actor:(Goal_event_row.Person "test") config
      ~title:"One unreadable reference" ~measure:(Goal_measure_fixture.done_when "1")
      ~procedure:"proof" () |> require "Goal" in
  let ctx : Tool_workspace.context = {config; agent_name="producer"} in
  let record () =
    Goal_verification.get_record_authoritative config ~goal_id:goal.id |> require "verification" in
  let before = record () in
  let refuse reference code =
    let result = Masc_test_deps.dispatch_workspace_as_person ctx ~name:"masc_goal_transition"
      ~args:(`Assoc ["goal_id", `String goal.id; "action", `String "request_complete";
        "evidence_refs", `List [`String (board_ref shared); `String reference]]) |> Option.get in
    (match result with
     | Tool_result.Failed _ -> ()
     | Tool_result.Completed _ | Tool_result.Deferred _ -> fail "partial evidence was accepted");
    let message = Tool_result.message result in
    let open Yojson.Safe.Util in
    let failure = Yojson.Safe.from_string message |> member "message" |> to_string |> Yojson.Safe.from_string in
    check string "reason" code (failure |> member "code" |> to_string);
    check string "only the rejected reference" reference (failure |> member "reference" |> to_string);
    check bool "the refusal carries no private body" false
      (String_util.contains_substring message restricted.body);
    check bool "no partial verification" true (record () = before);
    match Goal_store.find_goal config ~goal_id:goal.id with
    | Goal_store.Goal_found current -> check bool "no phase change" true (current.phase = Goal_phase.Executing)
    | Goal_store.Goal_absent | Goal_store.Store_unavailable _ -> fail "Goal unreadable after rejection"
  in
  refuse (board_ref restricted) "verification_source_access_denied";
  refuse "task:missing:receipt" "verification_source_unavailable")

let test_goal_request_freezes_sources () = with_fixture (fun config ->
  let post = post ~author:"peer" ~visibility:Board.Internal "Goal proof source" in
  let goal, _, _ = Goal_store.upsert_goal_with_events ~actor:(Goal_event_row.Person "test") config ~title:"Frozen Goal proof" ~measure:(Goal_measure_fixture.done_when "1") ~procedure:"proof" () |> require "Goal" in
  let ctx : Tool_workspace.context = {config; agent_name="producer"} in
  let result = Masc_test_deps.dispatch_workspace_as_person ctx ~name:"masc_goal_transition"
    ~args:(`Assoc ["goal_id", `String goal.id; "action", `String "request_complete";
      "evidence_refs", `List [`String (board_ref post)]]) |> Option.get in
  (match result with Tool_result.Completed _ -> () | _ -> fail (Tool_result.message result));
  let record = Goal_verification.get_record_authoritative config ~goal_id:goal.id |> require "Goal request" |> Option.get in
  let items = match record.completion with
    | Goal_verification.Proof_pending _ -> restored record.submitted_evidence
    | _ -> fail "Goal proof request not pending" in
  Board_dispatch.delete_post ~authorization:Board.Operator_deletion ~post_id:(Board.Post_id.to_string post.id) |> require_durable_deletion "remove live Goal source";
  let surface = VAT.create_goal_proof ~config ~submitted_evidence:items |> require "Goal snapshot surface" in
  let result = read surface "masc_board_post_get" (post_args post) in
  check string "Goal reads original body after deletion" post.body
    Yojson.Safe.Util.(result |> member "post" |> member "body" |> to_string))

let test_task_request_persists_snapshot () = with_fixture (fun config ->
  let p = post ~author:"producer" ~visibility:Board.Internal "Submitted body" in
  ignore (Masc_test_deps.add_task config ~title:"Submission source" ~priority:1 ~description:"");
  let task = List.hd (Workspace.read_backlog config).tasks in
  check bool "fixture has no contract" true (Option.is_none task.contract);
  let since_seq = (Log.Ring.bounds ()).total - 1 in
  submit_request config task ~verification_id:"snapshot-request" [board_ref p]
    |> require "submit request";
  let request = Verification.load_request config.base_path "snapshot-request" |> require "load request" in
  let items = match Yojson.Safe.Util.member "submitted_evidence" request.output with
    | `List rows -> List.map (fun row -> Store.submitted_evidence_item_of_yojson row |> require "decode request item") rows
    | _ -> fail "missing submission snapshot" in
  check bool "evidence persists without a completion contract" true (items <> []);
  let diagnostic = Log.Ring.recent ~since_seq ~module_filter:"Task" ()
    |> List.find_opt (fun (row : Log.Ring.entry) ->
      Yojson.Safe.Util.member "event" row.details = `String "verification_contract_gap") in
  (match diagnostic with
   | None -> fail "no structured contract-gap diagnostic"
   | Some row ->
     check bool "task id is not misreported as a Keeper" true (Option.is_none row.keeper_name);
     check bool "contract absence is separate from evidence" true
       (Yojson.Safe.Util.member "contract_present" row.details = `Bool false);
     check int "diagnostic counts submitted evidence independently"
       (List.length items)
       Yojson.Safe.Util.(member "submitted_reference_count" row.details |> to_int));
  let surface = VAT.create ~config ~producer:"producer" ~submitted_evidence:items |> require "request-bound surface" in
  Board_dispatch.delete_post ~authorization:Board.Operator_deletion ~post_id:(Board.Post_id.to_string p.id) |> require_durable_deletion "remove source";
  ignore (read surface "masc_board_post_get" (post_args p));
  (match submit_request config task ~verification_id:"missing-request" [board_ref p] with
   | Error _ -> () | Ok _ -> fail "submission with missing source committed");
  check bool "failed capture writes no verification request" true
    (Result.is_error (Verification.load_request config.base_path "missing-request")))

(* The Board takes a post whose text was cut inside a character. The record
   that holds the captured post must be readable once it was written, for the
   Task's reviewer and for the ledger all Goals share. *)
let test_a_source_with_a_broken_character_is_read_back () = with_fixture (fun config ->
  let p = post ~author:"producer" ~visibility:Board.Internal "cut inside a character \xEA" in
  let task = new_task config ~title:"Cut source" ~description:"" in
  let request_id = "cut-source" in
  submit_request config task ~verification_id:request_id [board_ref p]
    |> require "Task request";
  (match Store.inspect_submitted_evidence_for_authority ~base_path:config.base_path
     ~request_id ~task_id:task.id ~task_worker:"producer"
     ~authority:(Masc_domain.Human_operator {operator_id="judge"}) with
   | Store.Evidence_available {items; _} ->
     let surface = VAT.create ~config ~producer:"producer" ~submitted_evidence:items
       |> require "Task source surface" in
     ignore (read surface "masc_board_post_get" (post_args p))
   | Store.Evidence_unavailable {reason; _} ->
     fail (Store.evidence_access_failure_to_string ~request_id reason));
  let goal, _, _ = Goal_store.upsert_goal_with_events ~actor:(Goal_event_row.Person "test") config ~title:"Cut source" ~measure:(Goal_measure_fixture.done_when "1") ~procedure:"proof" () |> require "Goal" in
  let ctx : Tool_workspace.context = {config; agent_name="producer"} in
  let result = Masc_test_deps.dispatch_workspace_as_person ctx ~name:"masc_goal_transition"
    ~args:(`Assoc ["goal_id", `String goal.id; "action", `String "request_complete";
      "evidence_refs", `List [`String (board_ref p)]]) |> Option.get in
  (match result with Tool_result.Completed _ -> () | _ -> fail (Tool_result.message result));
  (* A ledger that changed on disk is read from disk, not from memory. *)
  Out_channel.with_open_gen [Open_wronly; Open_append; Open_binary] 0o600
    (Goal_verification.verifications_path config) (fun out -> output_string out "\n");
  match Goal_verification.get_record_authoritative config ~goal_id:goal.id with
  | Ok (Some {completion = Goal_verification.Proof_pending _; _}) -> ()
  | Ok (Some _ | None) -> fail "the Goal's proof request is not pending"
  | Error detail -> fail detail)

let test_large_sources_survive_actual_bridge () = with_fixture (fun config ->
  let open Yojson.Safe.Util in
  let payload = String.concat "" (List.init 5000 (fun _ -> "한글\"\\\n")) in
  let metadata = `Assoc ["panel", `String payload] in
  let board = post ~author:"producer" ~visibility:Board.Internal ~meta_json:metadata "Large Board source" in
  let task_row = new_task config ~title:"Large Task source" ~description:payload in
  let primary = Workspace.read_backlog_r config |> require "large Task primary" in
  let task, goal = surfaces config [board_ref board; "task:" ^ task_row.id] in
  let cursor_args args cursor = match args with
    | `Assoc fields -> `Assoc (("cursor", cursor) :: fields) | _ -> assert false in
  let bridge surface name args =
    let result = call surface name args in
    let content = match Tool_bridge.to_agent_core_typed_result ~base_path:config.Workspace.base_path result with
      | Ok result -> result.Agent_core.Types.content
      | Error error -> failf "bridge refused source page: %s" error.Agent_core.Types.message in
    check bool "actual model content stays within bridge budget" true
      (String.length content <= Tool_bridge.default_externalize_threshold_bytes);
    (* A spilled blob marker cannot parse as the source-page JSON contract. *)
    Yojson.Safe.from_string content in
  let reconstruct ?(follow=cursor_args) surface name args =
    let first = bridge surface name args in
    check string "large source advertises lossless continuation" "source_json_page"
      (first |> member "representation" |> to_string);
    let expected_digest = first |> member "source_sha256" |> to_string in
    let rec collect offset page parts =
      check int "pages are contiguous bytes" offset (page |> member "byte_offset" |> to_int);
      check string "all pages bind one source observation" expected_digest
        (page |> member "source_sha256" |> to_string);
      let content = page |> member "content" |> to_string in
      check bool "every page makes progress" true (String.length content > 0);
      let offset = offset + String.length content in
      match member "next_cursor" page with
      | `Null ->
        check int "complete byte count" offset (page |> member "total_bytes" |> to_int);
        let bytes = String.concat "" (List.rev (content :: parts)) in
        check string "reconstructed digest matches exact original" expected_digest
          (Agent_core_sha256.hex bytes);
        Yojson.Safe.from_string bytes, member "next_cursor" first
      | cursor -> collect offset (bridge surface name (follow args cursor)) (content :: parts) in
    collect 0 first [] in
  List.iter (fun surface ->
    List.iter (fun (name, args, expected) ->
      let reconstructed, cursor = reconstruct surface name args in
      check bool "entire original source including escapes and Unicode survives" true
        (reconstructed = expected);
      (match name with
       | "masc_board_post_get" ->
         (* The call named no comment arguments, and the cursor says so. *)
         check bool "a Board cursor carries the selection of its page" true
           (member "select" cursor = `Assoc [])
       | _ ->
         check bool "a source with no comment selection carries none" true
           (member "select" cursor = `Null);
         (match cursor with
          | `Assoc fields ->
            invalid_input surface name (cursor_args args (`Assoc (fields @ ["select", `Assoc []])))
          | _ -> fail "large source lacks continuation"));
      let invalid_hash = match cursor with `Assoc fields ->
        `Assoc (("source_sha256", `String (String.make 64 '0')) :: List.remove_assoc "source_sha256" fields)
        | _ -> fail "large source lacks continuation" in
      denied surface name (cursor_args args invalid_hash) "verification_source_unavailable";
      invalid_input surface name (cursor_args args (`Assoc ["source_sha256", `String "bad"; "byte_offset", `Int 0])))
      ["masc_board_post_get", post_args board,
        `Assoc ["source", `String "board"; "post", Board.post_to_yojson board;
          "comments", `List []; "pagination", `Assoc ["offset", `Int 0; "returned", `Int 0;
            "total", `Int 0; "has_more", `Bool false; "next_offset", `Null]];
       "keeper_tasks_list", task_args task_row.id,
        `Assoc ["source", `String "task"; "backlog_version", `Int primary.version;
          "backlog_last_updated", `String primary.last_updated; "task", Masc_domain.task_to_yojson task_row]])
    [task; goal];
  let private_post = post ~author:"producer" ~visibility:Board.Direct ~post_kind:Board.Human_post ~meta_json:metadata "@peer Private source" in
  let task_private = VAT.create ~config ~producer:"producer"
    ~submitted_evidence:(capture config (Evidence.Task_producer "producer") [board_ref private_post])
    |> require "private snapshot" in
  let private_page = bridge task_private "masc_board_post_get" (post_args private_post) in
  denied goal "masc_board_post_get"
    (cursor_args (post_args private_post) (member "next_cursor" private_page))
    "verification_source_access_denied";
  let first = bridge task "masc_board_post_get" (post_args board) in
  let cursor = member "next_cursor" first in
  ignore (Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id:(Board.Post_id.to_string board.id)
    ~author:"producer" ~content:"New source revision" ~ttl_hours:0 () |> require "changed source");
  let continued = bridge task "masc_board_post_get" (cursor_args (post_args board) cursor) in
  check string "live edits cannot invalidate submission paging" "source_json_page"
    (continued |> member "representation" |> to_string);
  (* A cursor carries the comment arguments that selected its page. A caller
     that drops them continues the same page, one that repeats them continues
     it too, and one that repeats a different selection is refused as an
     invalid request: the source is the submitted bytes and did not change. *)
  let threaded = post ~author:"producer" ~visibility:Board.Internal ~meta_json:metadata "Large threaded source" in
  let threaded_id = Board.Post_id.to_string threaded.id in
  let add_evidence content =
    Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id:threaded_id
      ~author:"producer" ~content ~ttl_hours:0 () |> require "thread comment" in
  List.iter (fun content -> ignore (add_evidence content))
    ["First evidence"; "Second evidence"; "Third evidence"];
  let threaded_surface = VAT.create ~config ~producer:"producer"
    ~submitted_evidence:(capture config (Evidence.Task_producer "producer") [board_ref threaded])
    |> require "threaded snapshot surface" in
  let selected = `Assoc ["post_id", `String threaded_id; "comment_offset", `Int 0; "comment_limit", `Int 2] in
  let bare _ cursor = `Assoc ["post_id", `String threaded_id; "cursor", cursor] in
  (* Resolve the order in the submitted thread, including ties in creation time. *)
  let pair, _ = reconstruct ~follow:bare threaded_surface "masc_board_post_get" selected in
  let first_evidence, second_evidence = match member "comments" pair with
    | `List [a; b] -> a, b
    | _ -> fail "the submitted selection did not return two comments" in
  let exact comment =
    `Assoc ["post_id", `String threaded_id; "comment_id", member "id" comment] in
  let chosen, exact_cursor =
    reconstruct ~follow:bare threaded_surface "masc_board_post_get" (exact second_evidence) in
  check bool "an exact selection survives every source chunk" true
    (member "comments" chosen = `List [second_evidence]);
  let selected_id = member "id" second_evidence in
  check bool "the cursor carries the requested id" true
    (member "select" exact_cursor = `Assoc ["comment_id", selected_id]);
  invalid_input threaded_surface "masc_board_post_get" (cursor_args (exact first_evidence) exact_cursor);
  invalid_input threaded_surface "masc_board_post_get"
    (cursor_args (`Assoc ["post_id", `String threaded_id;
                          "after_comment_id", selected_id; "comment_limit", `Int 1]) exact_cursor);
  (* The page bytes are identical. Only the selection tells the requests apart. *)
  let following = `Assoc ["post_id", `String threaded_id;
                          "after_comment_id", member "id" first_evidence; "comment_limit", `Int 1] in
  let same_reply, following_cursor = reconstruct threaded_surface "masc_board_post_get" following in
  check bool "two selections return identical source bytes" true (same_reply = chosen);
  invalid_input threaded_surface "masc_board_post_get" (cursor_args following exact_cursor);
  invalid_input threaded_surface "masc_board_post_get"
    (cursor_args (exact second_evidence) following_cursor);
  ignore (reconstruct threaded_surface "masc_board_post_get" (exact second_evidence));
  let without_select = function
    | `Assoc fields -> `Assoc (List.filter (fun (name, _) -> not (String.equal name "select")) fields)
    | other -> other in
  let first = bridge threaded_surface "masc_board_post_get" selected in
  let cursor = member "next_cursor" first in
  check (list string) "a Board cursor carries the selection of its page"
    ["byte_offset"; "select"; "source_sha256"]
    (cursor |> keys |> List.sort String.compare);
  check (list string) "the carried selection is the call's comment arguments"
    ["comment_limit"; "comment_offset"]
    (cursor |> member "select" |> keys |> List.sort String.compare);
  ignore (reconstruct threaded_surface "masc_board_post_get" selected);
  (* A cursor from before selections were carried is continued by the call's
     own arguments, as it always was. *)
  ignore (reconstruct ~follow:(fun args cursor -> cursor_args args (without_select cursor))
      threaded_surface "masc_board_post_get" selected);
  (* comment_tail=2 and comment_limit=2 both select the newest two comments,
     so a cursor that carries one is continued beside the other. *)
  let newest_two start = `Assoc ["post_id", `String threaded_id; start, `Int 2] in
  let beside start _ cursor = cursor_args (newest_two start) cursor in
  ignore (reconstruct ~follow:(beside "comment_limit")
      threaded_surface "masc_board_post_get" (newest_two "comment_tail"));
  ignore (reconstruct ~follow:(beside "comment_tail")
      threaded_surface "masc_board_post_get" (newest_two "comment_limit"));
  (* A different count is another page: a cursor for the newest two is not
     continued beside a call for the newest three. *)
  let tail_cursor =
    member "next_cursor" (bridge threaded_surface "masc_board_post_get" (newest_two "comment_tail")) in
  invalid_input threaded_surface "masc_board_post_get"
    (`Assoc ["post_id", `String threaded_id; "comment_limit", `Int 3; "cursor", tail_cursor]);
  invalid_input threaded_surface "masc_board_post_get"
    (`Assoc ["post_id", `String threaded_id; "comment_offset", `Int 1; "cursor", cursor]);
  (* A cursor that lost its selection, beside a call that names no comment
     arguments, reads another page. The source is the submitted bytes and did
     not change, so the refusal says what to pass. *)
  (match call threaded_surface "masc_board_post_get" (bare selected (without_select cursor)) with
   | Tool_result.Failed _ as result ->
     check bool "a cursor that lost its selection is told to pass next_cursor whole" true
       (String_util.contains_substring (Tool_result.message result) "pass next_cursor whole")
   | result ->
     failf "a cursor without its selection and without arguments continued: %s" (Tool_result.message result)))

let artifact reference content =
  Store.Evidence_artifact { reference; content; bytes = String.length content }
let artifact_args reference = `Assoc ["reference", `String reference]
let offers surface name =
  List.exists (fun (schema : Types_core.tool_schema) -> schema.name = name) (VAT.schemas surface)

(* The aggregate evidence cap keeps a complete artifact out of the review
   request. Its captured content is read back from the record under the actual
   bridge budget. No file exists here: the record is the only source. *)
let test_withheld_artifact_is_read_from_the_record () = with_fixture (fun config ->
  let open Yojson.Safe.Util in
  let cap = Store.verification_evidence_max_bytes in
  let head = "OMITTED_HEAD_4b1d\n" and tail = "\nOMITTED_TAIL_7e2c" in
  let body =
    head ^ String.make (cap - String.length head - String.length tail) 'z' ^ tail in
  let reference = "artifact:evidence/complete.txt" in
  (* A text too large for the record: the item keeps a content address and no
     content. *)
  let stored =
    match
      Tool_output.make_artifact_ref
        ~sha256:(Result.get_ok (Agent_core_sha256.of_hex (String.make 64 '0')))
        ~bytes:(cap + 1) ~preview:""
        ~mime:"text/plain"
    with
    | Ok blob -> Store.Evidence_artifact_body { reference = "artifact:oversize.txt"; blob }
    | Error error -> fail (Tool_output.make_error_to_string error) in
  let items =
    [ artifact "artifact:small.txt" "SMALL_BODY_9a0f"
    ; artifact reference body
    ; stored
    ; Store.Evidence_artifact_binary
        { reference = "artifact:shot.png"; bytes = 8
        ; sha256 = Result.get_ok (Agent_core_sha256.of_hex (String.make 64 '2'))
        ; format = Option.get (Store.binary_format_of_string "png"); body = None }
    ; Store.Evidence_artifact_unreadable
        { reference = "artifact:gone.txt"; reason = Store.Evidence_missing }
    ; Store.Evidence_note "run attached" ] in
  (* The transport decides what a request carries, and no second rule does.
     Here the stored body and the complete artifact past the aggregate cap
     are both left out, in item order. *)
  let omitted_of_transport items =
    Store.submitted_evidence_access_transport_to_yojson
      (Store.Evidence_available
         { request = { Store.id = "vr-1"; task_id = "task-1"; worker = "producer"; created_at = 0. }
         ; items })
    |> member "items" |> to_list
    |> List.filter_map (fun item ->
      if member "content_omitted" item = `Bool true
      then Some (member "reference" item |> to_string)
      else None)
  in
  check (list string) "the transport omits the capped artifact and the stored body"
    [ reference; "artifact:oversize.txt" ] (omitted_of_transport (restored items));
  let surface = VAT.create ~config ~producer:"producer" ~submitted_evidence:(restored items)
    |> require "request-bound surface" in
  let name = "keeper_artifact_read" in
  check bool "the review offers the record reader" true (offers surface name);
  let bridge args =
    let result = call surface name args in
    let content = match Tool_bridge.to_agent_core_typed_result ~base_path:config.Workspace.base_path result with
      | Ok result -> result.Agent_core.Types.content
      | Error error -> failf "bridge refused artifact page: %s" error.Agent_core.Types.message in
    check bool "artifact page stays within bridge budget" true
      (String.length content <= Tool_bridge.default_externalize_threshold_bytes);
    Yojson.Safe.from_string content in
  let named extra = `Assoc (("reference", `String reference) :: extra) in
  let digest = bridge (named []) |> member "sha256" |> to_string in
  let rec collect offset parts =
    let page = bridge (named ["offset", `Int offset]) in
    check int "a page starts where it was asked to" offset (page |> member "offset" |> to_int);
    check string "every page names the captured text" digest (page |> member "sha256" |> to_string);
    let parts = (page |> member "content" |> to_string) :: parts in
    if page |> member "eof" |> to_bool then List.rev parts
    else collect (page |> member "next_offset" |> to_int) parts in
  let pages = collect 0 [] in
  check bool "the text takes more than one page" true (List.length pages > 1);
  check string "the record yields the whole withheld content" body (String.concat "" pages);
  let hit = bridge (named ["contains", `String "OMITTED_TAIL"]) in
  check string "a search finds the last line at its offset"
    (Printf.sprintf "%d\tOMITTED_TAIL_7e2c" (cap - String.length tail + 1))
    (hit |> member "content" |> to_string);
  (* The store has never seen these bytes, so the digest names the record. *)
  check string "the digest reads the record too" (List.hd pages)
    (bridge (`Assoc ["sha256", `String digest]) |> member "content" |> to_string);
  (* The digest is the text's other name, and the record is read as the store
     is: a Keeper that reads the same bytes from the store gets the same
     answer to every request, and a request that fails is the same kind of
     failure to both. *)
  let stored_sha256 =
    (Tool_blob_store.put_durable
       (Tool_blob_store.create ~base_path:config.Workspace.base_path)
       ~bytes:body ~mime:"text/plain").Tool_output.sha256 in
  check string "the digest is the content's own" (Agent_core_sha256.to_hex stored_sha256) digest;
  List.iter (fun extra ->
    let by_sha256 = `Assoc (("sha256", `String digest) :: extra) in
    let keeper =
      Keeper_artifact_read.handle ~base_path:config.Workspace.base_path ~args:by_sha256 in
    let keeper_failure = match keeper.disposition with
      | Tool_result.Failed class_ -> Some class_
      | Tool_result.Completed () | Tool_result.Deferred () -> None in
    let label = Yojson.Safe.to_string (`Assoc extra) in
    List.iter (fun args ->
      let review = call surface name args in
      check string ("same answer " ^ label) keeper.raw_output (Tool_result.message review);
      check bool ("same kind of failure " ^ label) true
        (Tool_result.failure_class review = keeper_failure))
      [named extra; by_sha256])
    [ []
    ; ["offset", `Int 40; "max_bytes", `Int 12]
    ; ["offset", `Int cap]
    ; ["offset", `Int (cap + 1)]
    ; ["contains", `String "omitted"; "ignore_case", `Bool true]
    ; ["contains", `String "OMITTED"; "max_matches", `Int 1]
    ; ["contains", `String "OMITTED"; "offset", `Int (cap + 1)] ];
  (* The record holds only the address of a text stored whole. Both of its
     names reach the store's reader, which answers that this fixture stored no
     bytes there. *)
  List.iter (fun args ->
    match call surface name args with
    | Tool_result.Failed _ as result ->
      check bool "a text stored whole is read from the store" true
        (String_util.contains_substring (Tool_result.message result) "artifact_not_found")
    | result -> failf "a text stored whole reached a different reader: %s" (Tool_result.message result))
    [artifact_args "artifact:oversize.txt"; `Assoc ["sha256", `String (String.make 64 '0')]];
  (* The submission names these two and holds no text of them. The evidence
     list shows the binary's digest, so a call can use that name too. *)
  denied surface name (artifact_args "artifact:shot.png") "verification_source_unavailable";
  denied surface name (`Assoc ["sha256", `String (String.make 64 '2')])
    "verification_source_unavailable";
  denied surface name (artifact_args "artifact:gone.txt") "verification_source_unavailable";
  denied surface name (artifact_args "artifact:missing.txt") "verification_source_access_denied";
  denied surface name (artifact_args "note:run attached") "verification_source_access_denied";
  (* A hash of no text of this review is refused before any reader. *)
  denied surface name (`Assoc ["sha256", `String (String.make 64 '1')])
    "verification_source_access_denied";
  (* A call gives one name. *)
  invalid_input surface name (`Assoc []);
  invalid_input surface name (named ["sha256", `String digest]))

(* The reader is offered with every surface, because a web fetch can store a
   long page at any time. A carried artifact is read from the record too: the
   record holds its captured content whatever the transport carried. *)
let test_record_reader_is_offered_and_serves_a_carried_artifact () = with_fixture (fun config ->
  let surface = VAT.create ~config ~producer:"producer"
    ~submitted_evidence:(restored [ artifact "artifact:small.txt" "SMALL_BODY_9a0f" ])
    |> require "request-bound surface" in
  check bool "the review offers the record reader" true (offers surface "keeper_artifact_read");
  let carried = read surface "keeper_artifact_read" (artifact_args "artifact:small.txt") in
  check string "a carried artifact is served from the record" "SMALL_BODY_9a0f"
    (Yojson.Safe.Util.member "content" carried |> Yojson.Safe.Util.to_string))

let test_goal_selection_after_comment_expiry () = with_fixture (fun config ->
  let thread = post ~author:"producer" ~visibility:Board.Internal "Illustrated reply" in
  let post_id = Board.Post_id.to_string thread.id in
  let reader = Masc_board_handlers.Board_access.Operator in
  let comment ?(attachment_ids = []) content =
    Board_dispatch.add_comment ~reader ~post_id ~author:"peer" ~content ~attachment_ids
      ~ttl_hours:0 () |> require "reply to the post" in
  let bytes = Goal_image_limit_cases.one_pixel 'v' in
  let store = Attachment_store.create ~base_path:config.base_path in
  let image = Attachment_store.put ~origin:Attachment_store.User_upload ~created_by:"peer"
      ~retention:Attachment_store.Durable store ~bytes |> require "comment image" in
  let selected = "board-image:" ^ post_id ^ ":" ^ image.id in
  let capture () = Evidence.capture_goal ~config ~request_id:(Random_id.hex ~bytes:16)
      ~references:[board_ref thread; selected] in
  let denied label = match capture () with
    | Error { cause = Access_denied _; source_reference } ->
      check (option string) label (Some selected) source_reference
    | Error failure -> fail (Evidence.capture_error_to_string failure)
    | Ok _ -> fail label in
  let attach = comment ~attachment_ids:[image.id] in
  let oldest = attach "Thread participants only" in
  denied "a participant reply alone does not make its image public";
  let target = attach "@@all The exact evidence" in
  let items = match capture () with
    | Ok items -> restored items
    | Error failure -> fail (Evidence.capture_error_to_string failure) in
  let later = attach "After submission" in
  let board = Board_dispatch.backend () in
  let key (c : Board.comment) = Board.Comment_id.to_string c.id in
  let expire c =
    Hashtbl.replace board.Board.comments (key c) { c with Board.expires_at = 1.0 };
    board.next_expiry <- Board.Expiry_unscanned;
    check (pair int int) "sweep just this reply" (0, 1) (Board.sweep board) in
  expire oldest;
  let live () = Board_dispatch.get_comments ~reader ~post_id |> require "live replies" in
  check (list string) "the earlier reply alone is gone"
    (List.sort String.compare [key target; key later]) (List.map key (live ()) |> List.sort String.compare);
  expire target;
  check (list string) "only the later reply is still live" [key later] (List.map key (live ()));
  denied "the remaining participant reply cannot grant the image again";
  let review = VAT.create_goal_proof ~config ~submitted_evidence:items |> require "filed proof" in
  let exact c = `Assoc ["post_id", `String post_id; "comment_id", `String (key c)] in
  let reply = read review "masc_board_post_get" (exact target) in
  check bool "the submitted id still selects its original comment" true
    (Yojson.Safe.Util.member "comments" reply = `List [ Board.comment_to_yojson target ]);
  invalid_input review "masc_board_post_get" (exact later);
  match List.find_opt (function Store.Evidence_artifact_binary _ -> true | _ -> false) items with
  | None -> fail "the private proof copy was lost"
  | Some item ->
    check string "the selected original is still readable" bytes
      (Store.read_binary_body_base64 ~base_path:config.base_path item
       |> require "retained image" |> Base64.decode_exn))

let test_goal_request_captures_only_selected_image () = with_fixture (fun config ->
  let png = Rgb_png.encode ~width:1 ~height:1 ~rgb:"ggg" |> require "valid PNG" in
  let store = Attachment_store.create ~base_path:config.base_path in
  let image = Attachment_store.put ~origin:Attachment_store.User_upload
      ~created_by:"producer" ~retention:Attachment_store.Durable store ~bytes:png
    |> require "stored PNG" in
  let truncated = Attachment_store.put ~origin:Attachment_store.User_upload
      ~created_by:"producer" ~retention:Attachment_store.Durable store
      ~bytes:(String.sub png 0 (String.length png - 12))
    |> require "stored truncated PNG" in
  let image_post = Board_dispatch.create_post ~author:"producer"
      ~content:"Image proof" ~post_kind:Board.System_post ~visibility:Board.Internal
      ~attachment_ids:[image.id; truncated.id] ~ttl_hours:0 ()
    |> require "post with image" in
  let empty_post = post ~author:"producer" ~visibility:Board.Internal "Other thread" in
  let image_ref (p : Board.post) =
    "board-image:" ^ Board.Post_id.to_string p.id ^ ":" ^ image.id in
  let submit goal_id refs =
    let ctx : Tool_workspace.context = {config; agent_name="producer"} in
    Masc_test_deps.dispatch_workspace_as_person ctx ~name:"masc_goal_transition"
      ~args:(`Assoc ["goal_id", `String goal_id; "action", `String "request_complete";
        "evidence_refs", `List (List.map (fun ref_ -> `String ref_) refs)])
    |> Option.get in
  let make_goal title =
    let goal, _, _ = Goal_store.upsert_goal_with_events
        ~actor:(Goal_event_row.Person "test") config ~title
        ~measure:(Goal_measure_fixture.done_when "1") ~procedure:"proof" ()
      |> require "Goal" in goal.id in
  let record goal_id = Goal_verification.get_record_authoritative config ~goal_id
    |> require "Goal record" |> Option.get in
  let complete = function
    | Tool_result.Completed _ -> ()
    | result -> fail (Tool_result.message result) in
  let goal_id = make_goal "Selected image proof" in
  let refs = [board_ref image_post; image_ref image_post] in
  complete (submit goal_id refs);
  let captured = record goal_id in
  let request_id = match captured.completion with
    | Goal_verification.Proof_pending {request_id; _} -> request_id
    | _ -> fail "proof did not enter pending state" in
  let check_image items =
    match List.filter (function Store.Evidence_artifact_binary _ -> true | _ -> false)
       (restored items) with
   | [Store.Evidence_artifact_binary {reference; bytes; body; _} as item] ->
     check string "exact image locator" (image_ref image_post) reference;
     check int "exact byte count" (String.length png) bytes;
     check (option string) "body is owned by this proof request"
       (Some ("evidence/" ^ request_id ^ "/0.bin")) body;
     check string "stored original bytes" png
       (Store.read_binary_body_base64 ~base_path:config.base_path item
        |> require "filed image" |> Base64.decode_exn)
   | _ -> fail "expected exactly one filed image" in
  check_image captured.submitted_evidence;
  let question () =
    VAT.create_goal_review ~config ~goal_id |> require "pending Goal review"
    |> VAT.goal_review_question_binding in
  let read_thread items =
    let surface = VAT.create_goal_proof ~config ~submitted_evidence:items
      |> require "Goal proof surface" in
    read surface "masc_board_post_get" (post_args image_post) in
  let first_question = question () in
  let original = read_thread captured.submitted_evidence in
  let post_id = Board.Post_id.to_string image_post.id in
  ignore (Board_dispatch.update_post ~post_id ~editor:"producer" ~content:"Later text" ()
    |> require "edit the submitted post");
  ignore (Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator
    ~post_id ~author:"peer" ~content:"Later comment" ~ttl_hours:0 ()
    |> require "reply after submission");
  let live = capture config Evidence.Goal_workspace [board_ref image_post] in
  check bool "a fresh read sees the edited thread" false (read_thread live = original);
  complete (submit goal_id (List.rev refs));
  let retried = record goal_id in
  check bool "repeat retains the original capture" true (captured = retried);
  check string "repeat keeps the original proof question" first_question (question ());
  check bool "the reviewer still reads the submitted thread" true
    (read_thread retried.submitted_evidence = original);
  let changed = submit goal_id [board_ref image_post] in
  check bool "a retry cannot drop its selected image" false (Tool_result.is_success changed);
  check string "changing the selection conflicts with the pending proof" "conflict"
    Yojson.Safe.Util.(Tool_result.message changed |> Yojson.Safe.from_string
      |> member "error_code" |> to_string);
  let after_refusal = record goal_id in
  check bool "a refused change keeps the pending request" true (after_refusal = captured);
  check_image after_refusal.submitted_evidence;
  check string "a refused change leaves the original question" first_question (question ());
  let other = make_goal "Unselected image proof" in
  (match submit other [board_ref empty_post; image_ref empty_post] with
   | Tool_result.Failed _ -> ()
   | _ -> fail "an image outside the submitted thread was accepted");
  let primary = Goal_verification.verifications_path config in
  let evidence_dir = Filename.concat (Common.masc_dir_from_base_path
      ~base_path:config.base_path) Store.evidence_body_directory in
  let filed_requests () = Sys.readdir evidence_dir |> Array.to_list |> List.sort String.compare in
  let other_record () =
    Goal_verification.get_record_authoritative config ~goal_id:other
    |> require "read the Goal whose write was refused" in
  let other_before = other_record () in
  let before = filed_requests () in
  let truncated_ref = "board-image:" ^ Board.Post_id.to_string image_post.id ^ ":" ^ truncated.id in
  (match submit other (truncated_ref :: refs) with
   | Tool_result.Failed _ as result ->
     check bool "refusal names the truncated image" true
       (Astring.String.is_infix ~affix:truncated_ref (Tool_result.message result))
   | _ -> fail "a truncated PNG was accepted");
  check (list string) "malformed input wrote no image bodies" before (filed_requests ());
  check bool "malformed input wrote no proof record" true
    (Goal_verification.get_record_authoritative config ~goal_id:other
     |> require "uncommitted proof record" |> Option.is_none);
  let block_write path f =
    let stage = Masc_test_deps.write_stage path in
    Unix.mkdir stage 0o700;
    Fun.protect ~finally:(fun () -> Unix.rmdir stage) f in
  block_write primary (fun () ->
    match submit other refs with
    | Tool_result.Failed _ as result ->
      check bool "request reached the failing primary write" true
        (Astring.String.is_infix ~affix:"backend_set failed" (Tool_result.message result))
    | _ -> fail "a failed primary write recorded a new request");
  check (list string) "uncommitted snapshot removed" before (filed_requests ());
  check bool "the failed request is absent from the primary" true
    (other_before = other_record ());
  check bool "prior proof unchanged" true (captured = record goal_id);
  check_image (record goal_id).submitted_evidence;
  check (option string) "Board original unchanged" (Some png)
    (Attachment_store.get_bytes_by_sha256 store ~sha256:(Agent_core_sha256.digest_string png)
     |> require "Board original");
  let mirror = primary ^ Common.recovery_mirror_suffix in
  let with_mirror_failure = make_goal "Image proof with unavailable recovery mirror" in
  block_write mirror (fun () -> complete (submit with_mirror_failure refs));
  (match List.find_opt (function Store.Evidence_artifact_binary _ -> true | _ -> false)
      (record with_mirror_failure).submitted_evidence with
   | Some item -> check string "primary commit keeps the image after mirror failure" png
       (Store.read_binary_body_base64 ~base_path:config.base_path item
        |> require "committed image" |> Base64.decode_exn)
   | None -> fail "the primary commit did not retain the image manifest");
  complete (submit other [board_ref image_post]);
  check bool "another proof holds no unselected binary" false
    (List.exists (function Store.Evidence_artifact_binary _ -> true | _ -> false)
       (record other).submitted_evidence))

let () = run "Verifier submitted collaboration sources" ["submission", [
  test_case "Task and Goal submission preserve exact prior committed state" `Quick test_task_sources_preserve_committed_state;
  test_case "Task source rejects wrong identity and recovered primary" `Quick test_task_source_failure_boundaries;
  test_case "submission freezes author and comments" `Quick test_submission_freezes_sources;
  test_case "capture authority, corruption and persistence roundtrip" `Quick test_capture_failures_and_corruption;
  test_case "ten full-size Board images reach the Goal reader and eleven are refused" `Quick
    (fun () -> with_fixture Goal_image_limit_cases.at_capacity);
  test_case "an oversized or ephemeral image cannot enter a Goal proof" `Quick
    (fun () -> with_fixture Goal_image_limit_cases.refused_images);
  test_case "a truncated image refuses the whole selection before filing" `Quick
    (fun () -> with_fixture Goal_image_limit_cases.incomplete_images);
  test_case "a changed attachment byte count refuses capture" `Quick
    (fun () -> with_fixture Goal_image_limit_cases.wrong_byte_count);
  test_case "a failed second write removes only the new copies" `Quick
    (fun () -> with_fixture Goal_image_limit_cases.interrupted_filing);
  test_case "one refused Goal source identifies the failed input and commits nothing" `Quick test_goal_request_refuses_one_source;
  test_case "Goal request owns source before completion proof" `Quick test_goal_request_freezes_sources;
  test_case "Goal proof captures only the selected Board image" `Quick test_goal_request_captures_only_selected_image;
  test_case "the selected comment and image survive expiry only in the filed proof" `Quick
    test_goal_selection_after_comment_expiry;
  test_case "Task request owns snapshot before commit" `Quick test_task_request_persists_snapshot;
  test_case "a source with a broken character is read back" `Quick test_a_source_with_a_broken_character_is_read_back;
  test_case "full Board and Task bytes survive actual bridge paging" `Quick test_large_sources_survive_actual_bridge;
  test_case "withheld artifact is read from the record, not the file" `Quick test_withheld_artifact_is_read_from_the_record;
  test_case "record reader is offered and serves a carried artifact" `Quick test_record_reader_is_offered_and_serves_a_carried_artifact]]

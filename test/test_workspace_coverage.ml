module Types = Masc_domain

(** Comprehensive coverage tests for Workspace module

    Target: 35+ additional tests covering:
    - Batch operations
    - Task transitions (claim_next, update_priority, cancel, release)
    - Pause/Resume functionality
    - GC and cleanup
    - Result-returning variants (_r functions)
    - Raw data accessors
    - Edge cases not covered in test_workspace.ml
*)

open Masc
let () = Workspace_metric_hooks.install ()

let () = Mirage_crypto_rng_unix.use_default ()
let () = Workspace_metric_hooks.install ()

(* ============================================================ *)
(* Test Helpers                                                  *)
(* ============================================================ *)

(** Check for cancel emoji *)
let _contains_cancel result =
  String.length result >= 4 && String.sub result 0 4 = "\xF0\x9F\x9A\xAB" (* 🚫 *)
;;

(** Substring check helper *)
let str_contains s substring =
  let len_s = String.length s in
  let len_sub = String.length substring in
  if len_sub > len_s
  then false
  else (
    let rec check i =
      if i > len_s - len_sub
      then false
      else if String.sub s i len_sub = substring
      then true
      else check (i + 1)
    in
    check 0)
;;

(** Legacy string APIs are gradually moving away from emoji-prefixed messages.
    Treat a non-empty message without known problem text as success. *)
let starts_with s prefix =
  let len_s = String.length s in
  let len_prefix = String.length prefix in
  len_s >= len_prefix && String.sub s 0 len_prefix = prefix

let contains_any haystack needles =
  List.exists (str_contains haystack) needles

let has_legacy_result_prefix prefix result = starts_with result prefix

let contains_problem_result result =
  let lower = String.lowercase_ascii result in
  has_legacy_result_prefix "\xE2\x9D\x8C" result
  || contains_any lower
       [ "error:"
       ; "[taskerror]"
       ; "[agenterror]"
       ; "[systemerror]"
       ; "not found"
       ; "notfound"
       ; "not initialized"
       ; "notinitialized"
       ; "not joined"
       ; "notjoined"
       ; "invalid"
       ; "invalidstate"
       ; "empty"
       ; "too long"
       ; "blocked"
       ; "already claimed"
       ; "cannot"
       ; "rejected"
       ; "was not in the namespace"
       ; "requires"
       ]

(** Check for semantic success across legacy string result formats. *)
let contains_check result =
  has_legacy_result_prefix "\xE2\x9C\x85" result
  || (String.trim result <> "" && not (contains_problem_result result))

let verification_id_for_task config task_id =
  match
    Workspace.get_tasks_raw config
    |> List.find_opt (fun (task : Masc_domain.task) -> String.equal task.id task_id)
  with
  | Some
      { task_status = Masc_domain.AwaitingVerification { verification_id; _ }; _ } ->
    verification_id
  | Some _ -> Alcotest.failf "task %s is not awaiting verification" task_id
  | None -> Alcotest.failf "task %s not found" task_id

(** Check for cancel emoji *)
let _contains_cancel result =
  String.length result >= 4 && String.sub result 0 4 = "\xF0\x9F\x9A\xAB"  (* 🚫 *)

(** Create fresh test environment with cleanup.
    Wrapped in Eio_main.run because Workspace.init uses Eio.Mutex internally.
    [pooled] gives the test a worker domain. *)
let with_test_env ?(pooled = false) f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  if pooled
  then
    Domain_pool_ref.set
      (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests
  @@ fun () ->
  let tmp_dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf
         "masc_coverage_%d_%d"
         (Unix.getpid ())
         (int_of_float (Unix.gettimeofday () *. 1000.)))
  in
  Unix.mkdir tmp_dir 0o755;
  let config = Workspace.default_config tmp_dir in
  let _ = Workspace.init config ~agent_name:(Some "claude") in
  try
    f config;
    let _ = Workspace.reset config in
    Unix.rmdir tmp_dir
  with
  | e ->
    let _ = Workspace.reset config in
    Unix.rmdir tmp_dir;
    raise e
;;

let latest_ring_seq () =
  match Log.Ring.recent ~limit:1 () with
  | entry :: _ -> entry.seq
  | [] -> 0
;;

let detail_string details key =
  match details with
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | Some (`String value) -> Some value
     | _ -> None)
  | _ -> None
;;

let detail_matches details expected =
  List.for_all
    (fun (key, value) ->
       match detail_string details key with
       | Some actual -> String.equal actual value
       | None -> false)
    expected
;;

let find_agent_name_by_prefix config prefix =
  match
    List.find_opt
      (fun (agent : Masc_domain.agent) -> String.starts_with ~prefix agent.name)
      (Workspace.get_agents_raw config)
  with
  | Some agent -> agent.name
  | None -> Alcotest.failf "agent with prefix %s not found" prefix
;;

let transition_done_r config ~agent_name ~task_id ~notes =
  let evidence_notes =
    if String.equal (String.trim notes) ""
    then "test completion evidence"
    else notes
  in
  match
    Workspace.get_tasks_raw config
    |> List.find_opt (fun (task : Masc_domain.task) -> String.equal task.id task_id)
  with
  | Some { task_status = Masc_domain.Done _; _ } ->
    Workspace.transition_task_r config ~agent_name ~task_id
      ~action:Masc_domain.Done_action ~notes:evidence_notes ()
  | Some _ | None ->
    (match
       Workspace.transition_task_r config ~agent_name ~task_id
         ~action:Masc_domain.Submit_for_verification ~notes:evidence_notes ()
     with
     | Error _ as error -> error
     | Ok _ ->
       (* No peer-keeper claim: the verdict comes from a completion authority. *)
       Workspace.commit_verdict_r
         config
         ~authority:(Masc_domain.Human_operator { operator_id = "operator-test" })
         ~verdict:Masc_domain.Verdict_approved
         ~task_id
         ~verification_id:(verification_id_for_task config task_id)
         ~notes:("verified: " ^ evidence_notes)
         ()
       |> Result.map (fun (o : Workspace.transition_outcome) -> o.Workspace.message))
;;

let transition_done config ~agent_name ~task_id ~notes =
  match transition_done_r config ~agent_name ~task_id ~notes with
  | Ok msg -> msg
  | Error err -> Masc_domain.masc_error_to_string err
;;

let audit_has_entry entries ~agent_id ~action ~details =
  List.exists
    (fun (entry : Masc_test_deps.Audit_rows.row) ->
       String.equal entry.agent_id agent_id
       && Masc_test_deps.Audit_rows.has_action action entry
       && detail_matches entry.details details)
    entries
;;

let ring_has_entry entries ~details =
  List.exists
    (fun (entry : Log.Ring.entry) -> detail_matches entry.details details)
    entries
;;

(* ============================================================ *)
(* Batch Operations Tests                                        *)
(* ============================================================ *)

let test_batch_add_tasks () =
  with_test_env (fun config ->
    let tasks =
      [ "Task A", 1, "Description A", None
      ; "Task B", 2, "Description B", None
      ; "Task C", 3, "Description C", None
      ]
    in
    let result = Workspace.batch_add_tasks config tasks in
    Alcotest.(check bool) "batch add success" true (contains_check result);
    Alcotest.(check bool) "contains task-001" true (str_contains result "task-001");
    Alcotest.(check bool) "contains task-003" true (str_contains result "task-003"))
;;

let test_batch_add_empty_list () =
  with_test_env (fun config ->
    let result = Workspace.batch_add_tasks config [] in
    Alcotest.(check bool)
      "batch add empty returns something"
      true
      (String.length result > 0))
;;

let test_batch_add_single_task () =
  with_test_env (fun config ->
    let result = Workspace.batch_add_tasks config [ "Single", 1, "Only one", None ] in
    Alcotest.(check bool) "single task batch" true (contains_check result))
;;

let test_batch_add_preserves_priorities () =
  with_test_env (fun config ->
    let tasks = [ "High Priority", 1, "", None; "Low Priority", 5, "", None ] in
    let _ = Workspace.batch_add_tasks config tasks in
    let task_list = Workspace.list_tasks config in
    Alcotest.(check bool)
      "shows priorities"
      true
      (str_contains task_list "[1]" && str_contains task_list "[5]"))
;;

(* ============================================================ *)
(* Claim Next Tests                                              *)
(* ============================================================ *)

(* [Workspace.claim_next] was a string-rendering convenience over
   [claim_next_r] with no production caller; its prose told the model what
   to do next ("ACTION: Stop task-checking"), so it was removed from lib.
   These assertions predate the typed result and only need the claimed task
   id or a non-success marker, so the projection lives here in the harness
   where it reaches no model. *)
let claim_next config ~agent_name =
  match Workspace.claim_next_r config ~agent_name () with
  | Masc_domain.Claim_next_claimed { message; _ } -> message
  | Masc_domain.Claim_next_no_unclaimed -> "No unclaimed tasks."
  | Masc_domain.Claim_next_error e -> Printf.sprintf "Error: %s" e
;;

let test_claim_next_basic () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test Task" ~priority:1 ~description:"" in
    let result = claim_next config ~agent_name:"claude" in
    Alcotest.(check bool) "claim next success" true (contains_check result);
    Alcotest.(check bool) "has task id" true (str_contains result "task-001"))
;;

let test_claim_next_priority_order () =
  with_test_env (fun config ->
    (* Add tasks in non-priority order *)
    let _ = Workspace.add_task config ~title:"Low" ~priority:5 ~description:"" in
    let _ = Workspace.add_task config ~title:"High" ~priority:1 ~description:"" in
    let _ = Workspace.add_task config ~title:"Medium" ~priority:3 ~description:"" in
    (* Should claim highest priority (lowest number) first *)
    let result = claim_next config ~agent_name:"claude" in
    Alcotest.(check bool)
      "claims high priority first"
      true
      (str_contains result "[P1]" || str_contains result "task-002"))
;;

let test_claim_next_empty_backlog () =
  with_test_env (fun config ->
    let result = claim_next config ~agent_name:"claude" in
    Alcotest.(check bool) "no tasks message" true (str_contains result "No unclaimed"))
;;

let test_claim_next_all_claimed () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Only Task" ~priority:1 ~description:"" in
    let _ = Workspace.claim_task_r config ~agent_name:"gemini" ~task_id:"task-001" () in
    let result = claim_next config ~agent_name:"claude" in
    Alcotest.(check bool) "no unclaimed tasks" true (str_contains result "No unclaimed"))
;;

let test_claim_next_skips_done_and_cancelled () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Done Task" ~priority:1 ~description:"" in
    let _ = Workspace.add_task config ~title:"Cancelled Task" ~priority:2 ~description:"" in
    let _ = Workspace.add_task config ~title:"Todo Task" ~priority:3 ~description:"" in
    let _ = Workspace.claim_task_r config ~agent_name:"alice" ~task_id:"task-001" () in
    let _ =
      transition_done config ~agent_name:"alice" ~task_id:"task-001" ~notes:"done"
    in
    (match
       Workspace.transition_task_r
config
~agent_name:"alice"
~task_id:"task-002"
~action:Masc_domain.Cancel
~reason:"cancelled"
()
     with
    | Ok _ -> ()
    | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e));
    let result = claim_next config ~agent_name:"claude" in
    Alcotest.(check bool)
      "claims the remaining todo task"
      true
      (str_contains result "task-003");
    let tasks = Workspace.get_tasks_raw config in
    let status_of task_id =
      match
        List.find_opt (fun (t : Masc_domain.task) -> String.equal t.id task_id) tasks
      with
      | Some task -> Masc_domain.task_status_to_string task.task_status
      | None -> Alcotest.failf "missing task %s" task_id
    in
    Alcotest.(check string) "done task preserved" "done" (status_of "task-001");
    Alcotest.(check string) "cancelled task preserved" "cancelled" (status_of "task-002");
    Alcotest.(check string) "todo task claimed" "claimed" (status_of "task-003"))
;;

let test_claim_next_terminal_only_backlog () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Done Task" ~priority:1 ~description:"" in
    let _ = Workspace.add_task config ~title:"Cancelled Task" ~priority:2 ~description:"" in
    let _ = Workspace.claim_task_r config ~agent_name:"alice" ~task_id:"task-001" () in
    let _ =
      transition_done config ~agent_name:"alice" ~task_id:"task-001" ~notes:"done"
    in
    (match
       Workspace.transition_task_r
config
~agent_name:"alice"
~task_id:"task-002"
~action:Masc_domain.Cancel
~reason:"cancelled"
()
     with
     | Ok _ -> ()
     | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e));
    let result = claim_next config ~agent_name:"claude" in
    Alcotest.(check bool)
      "terminal backlog reports no unclaimed tasks"
      true
      (str_contains result "No unclaimed"))
;;

let test_claim_next_consecutive () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"First" ~priority:1 ~description:"" in
    let _ = Workspace.add_task config ~title:"Second" ~priority:2 ~description:"" in
    let r1 = claim_next config ~agent_name:"claude" in
    let r2 = claim_next config ~agent_name:"gemini" in
    Alcotest.(check bool) "first claim success" true (contains_check r1);
    Alcotest.(check bool) "second claim success" true (contains_check r2);
    (* Different agents should get different tasks *)
    Alcotest.(check bool)
      "different tasks"
      true
      (str_contains r1 "task-001" || str_contains r2 "task-002"))
;;

let test_claim_next_reconciles_stale_agent_current_task () =
  with_test_env (fun config ->
    let agent_name =
      match Workspace.get_agents_raw config with
      | [ agent ] -> agent.Masc_domain.name
      | _ -> Alcotest.fail "expected exactly one bound agent"
    in
    let _ = Workspace.add_task config ~title:"Cancelled already" ~priority:1 ~description:"" in
    let _ = Workspace.claim_task_r config ~agent_name ~task_id:"task-001" () in
    (match
       Workspace.transition_task_r
         config
         ~agent_name
         ~task_id:"task-001"
         ~action:Masc_domain.Cancel
         ~reason:"terminal stale-cache fixture"
         ()
     with
     | Ok _ -> ()
     | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e));
    let agent_file =
      Filename.concat (Workspace.agents_dir config) (Workspace.safe_filename agent_name ^ ".json")
    in
    let stale_agent =
      match Workspace.read_json config agent_file |> Masc_domain.agent_of_yojson with
      | Ok agent ->
        { agent with status = Masc_domain.Busy; current_task = Some "task-001" }
      | Error msg -> Alcotest.fail ("agent parse failed: " ^ msg)
    in
    Workspace.write_json config agent_file (Masc_domain.agent_to_yojson stale_agent);
    match Workspace.claim_next_r config ~agent_name () with
    | Workspace.Claim_next_no_unclaimed ->
      let agents = Workspace.get_agents_raw config in
      let agent_after =
        List.find_opt
          (fun (agent : Masc_domain.agent) -> String.equal agent.name agent_name)
          agents
      in
      (match agent_after with
       | Some agent ->
         Alcotest.(check (option string))
           "stale current_task cleared"
           None
           agent.current_task;
         Alcotest.(check string)
           "status reset to active"
           "active"
           (Masc_domain.agent_status_to_string agent.status)
       | None -> Alcotest.fail "agent missing after reconcile")
    | _ -> Alcotest.fail "expected no_unclaimed after stale reconcile")
;;

let test_status_hides_stale_agent_current_task_without_writing () =
  (
    with_test_env (fun config ->
      let agent_name =
        match Workspace.get_agents_raw config with
        | [ agent ] -> agent.Masc_domain.name
        | _ -> Alcotest.fail "expected exactly one bound agent"
      in
      let _ =
        Workspace.add_task config ~title:"Awaiting verifier" ~priority:1 ~description:""
      in
      let _ = Workspace.claim_task_r config ~agent_name ~task_id:"task-001" () in
      (match
         Workspace.transition_task_r
           config
           ~agent_name
           ~task_id:"task-001"
           ~action:Masc_domain.Submit_for_verification
           ~notes:"verification setup notes"
           ()
       with
       | Ok _ -> ()
       | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e));
      let agent_file =
        Filename.concat
          (Workspace.agents_dir config)
          (Workspace.safe_filename agent_name ^ ".json")
      in
      let stale_agent =
        match Workspace.read_json config agent_file |> Masc_domain.agent_of_yojson with
        | Ok agent ->
          { agent with status = Masc_domain.Busy; current_task = Some "task-001" }
        | Error msg -> Alcotest.fail ("agent parse failed: " ^ msg)
      in
      Workspace.write_json config agent_file (Masc_domain.agent_to_yojson stale_agent);
      let output = Workspace.status config in
      Alcotest.(check bool)
        "status renders stale task as idle"
        true
        (str_contains output (Printf.sprintf "%s → idle" agent_name));
      let agent_after =
        match Workspace.read_json config agent_file |> Masc_domain.agent_of_yojson with
        | Ok agent -> agent
        | Error msg -> Alcotest.fail ("agent parse failed after status: " ^ msg)
      in
      Alcotest.(check (option string))
        "status read does not clear stale current_task"
        (Some "task-001")
        agent_after.current_task;
      Alcotest.(check string)
        "status read does not reset stored status"
        "busy"
        (Masc_domain.agent_status_to_string agent_after.status)))
;;

(** An agent that already holds a Task claims the next unclaimed one. *)
let test_claim_next_claims_another_task_while_holding_one () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Alpha" ~priority:1 ~description:"" in
    let _ = Workspace.add_task config ~title:"Beta" ~priority:2 ~description:"" in
    let claimed_id = function
      | Workspace.Claim_next_claimed { task_id; _ } -> task_id
      | Workspace.Claim_next_no_unclaimed -> Alcotest.fail "expected a claim, got none"
      | Workspace.Claim_next_error e -> Alcotest.fail e
    in
    let first = claimed_id (Workspace.claim_next_r config ~agent_name:"claude" ()) in
    let second = claimed_id (Workspace.claim_next_r config ~agent_name:"claude" ()) in
    Alcotest.(check (list string))
      "both tasks claimed in priority order"
      [ "task-001"; "task-002" ]
      [ first; second ];
    let holders =
      Workspace.get_tasks_raw config
      |> List.filter_map (fun (task : Masc_domain.task) ->
        match Masc_domain.task_assignee_of_status task.task_status with
        | Some holder -> Some (task.id, holder)
        | None -> None)
    in
    Alcotest.(check (list (pair string string)))
      "claude holds both tasks"
      [ "task-001", "claude"; "task-002", "claude" ]
      holders)
;;

let write_tasks config tasks =
  (* [write_backlog] stamps version/last_updated at the commit point. *)
  let backlog = Workspace.read_backlog config in
  Workspace.write_backlog config { backlog with tasks }
;;

(* Every commit must advance [version] by exactly one, stamped at the single
   commit point rather than by caller convention. A caller that kept a manual
   bump would surface here as a +2 jump. *)
let test_backlog_version_monotonic_per_commit () =
  with_test_env
  @@ fun config ->
  let v0 = (Workspace.read_backlog config).version in
  write_tasks config [];
  let v1 = (Workspace.read_backlog config).version in
  Alcotest.(check int) "first commit bumps by exactly one" (v0 + 1) v1;
  write_tasks config [];
  let v2 = (Workspace.read_backlog config).version in
  Alcotest.(check int) "second commit bumps by exactly one" (v1 + 1) v2;
  let _ =
    Workspace.batch_add_tasks config [ ("revision probe", 1, "edge clock", None) ]
  in
  let v3 = (Workspace.read_backlog config).version in
  Alcotest.(check int) "task creation commits exactly one revision" (v2 + 1) v3
;;

(* Decoder contract: [version] is required. An absent, malformed, or
   non-positive value is corruption of the CAS/edge token and must fail the
   decode instead of silently rewinding the clock to 1. *)
let test_backlog_version_decode_contract () =
  let decode s = Masc_domain.backlog_of_yojson (Yojson.Safe.from_string s) in
  (match decode {|{"tasks": []}|} with
   | Ok b -> Alcotest.failf "absent version must fail, decoded %d" b.version
   | Error _ -> ());
  (match
     decode
       {|{"tasks": [], "last_updated": "2026-08-03T00:00:00Z", "version": 899, "pending_completion_rejections": [], "delivered_completion_rejections": []}|}
   with
   | Ok b -> Alcotest.(check int) "present version round-trips" 899 b.version
   | Error e -> Alcotest.failf "valid version must decode: %s" e);
  (match decode {|{"tasks": [], "version": "899"}|} with
   | Ok b -> Alcotest.failf "string version must fail, decoded %d" b.version
   | Error _ -> ());
  (match decode {|{"tasks": [], "version": 899.0}|} with
   | Ok b -> Alcotest.failf "float version must fail, decoded %d" b.version
   | Error _ -> ());
  (match decode {|{"tasks": [], "version": null}|} with
   | Ok b -> Alcotest.failf "explicit null version must fail, decoded %d" b.version
   | Error _ -> ());
  List.iter
    (fun value ->
       match decode (Printf.sprintf {|{"tasks": [], "version": %d}|} value) with
       | Ok b -> Alcotest.failf "non-positive version must fail, decoded %d" b.version
       | Error _ -> ())
    [ 0; -5 ]
;;

let task_by_id config task_id =
  match
    List.find_opt
      (fun (t : Masc_domain.task) -> String.equal t.id task_id)
      (Workspace.get_tasks_raw config)
  with
  | Some task -> task
  | None -> Alcotest.failf "%s not found" task_id
;;

let update_task config task_id f =
  let backlog = Workspace.read_backlog config in
  let tasks =
    List.map
      (fun (t : Masc_domain.task) ->
         if String.equal t.id task_id then f t else t)
      backlog.tasks
  in
  write_tasks config tasks
;;

let assert_claimed_by config task_id agent_name =
  let task = task_by_id config task_id in
  match task.task_status with
  | Masc_domain.Claimed { assignee; _ } ->
    Alcotest.(check string) "claimed assignee" agent_name assignee
  | status ->
    Alcotest.failf
      "expected %s to be claimed, got %s"
      task_id
      (Masc_domain.task_status_to_string status)
;;

let done_status assignee =
  Masc_domain.Done
    { assignee; completed_at = Masc_domain.now_iso (); notes = Some "completed" }
;;

(* A Done task is terminal for every actor — re-running completed work
   creates a new task linked via predecessor_task_id. *)
let test_claim_next_done_task_is_terminal () =
  with_test_env (fun config ->
    let claude = find_agent_name_by_prefix config "claude" in
    let _ =
      Workspace.add_task config ~title:"Completed coordination task" ~priority:1 ~description:""
    in
    update_task config "task-001" (fun (t : Masc_domain.task) ->
      { t with task_status = done_status "prior-agent" });
    match Workspace.claim_next_r config ~agent_name:claude () with
    | Workspace.Claim_next_no_unclaimed ->
      let task = task_by_id config "task-001" in
      Alcotest.(check string)
        "completed task stays done"
        "done"
        (Masc_domain.task_status_to_string task.task_status)
    | Workspace.Claim_next_claimed { task_id; _ } ->
      Alcotest.failf "Done task must be terminal, got claim of %s" task_id
    | Workspace.Claim_next_error msg -> Alcotest.fail msg)
;;

let test_release_cycles_keep_the_task_claimable () =
  with_test_env (fun config ->
    let claude = find_agent_name_by_prefix config "claude" in
    let _ = Workspace.add_task config ~title:"Retryable task" ~priority:1 ~description:"" in
    for _ = 1 to 3 do
      (match Workspace.claim_task_r config ~agent_name:claude ~task_id:"task-001" () with
       | Ok _ -> ()
       | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e));
      match Workspace.release_task_r config ~agent_name:claude ~task_id:"task-001" () with
      | Ok _ -> ()
      | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e)
    done;
    let task = task_by_id config "task-001" in
    Alcotest.(check int) "release cycles still tracked" 3 task.cycle_count;
    match Workspace.claim_task_r config ~agent_name:claude ~task_id:"task-001" () with
    | Ok _ -> ()
    | Error e ->
      Alcotest.fail
        ("retryable task should remain claimable: " ^ Masc_domain.masc_error_to_string e))
;;

(* ============================================================ *)
(* Update Priority Tests                                         *)
(* ============================================================ *)

let test_update_priority () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:5 ~description:"" in
    let result = Workspace.update_priority config ~task_id:"task-001" ~priority:1 in
    match result with
    | Ok (Workspace.Updated { old_priority; new_priority; _ }) ->
      Alcotest.(check int) "old priority" 5 old_priority;
      Alcotest.(check int) "new priority" 1 new_priority
    | Ok (Workspace.Not_found _) -> Alcotest.fail "updated task was reported missing"
    | Error _ -> Alcotest.fail "priority update failed")
;;

let test_update_priority_nonexistent () =
  with_test_env (fun config ->
    let result = Workspace.update_priority config ~task_id:"task-999" ~priority:1 in
    match result with
    | Ok (Workspace.Not_found { task_id }) -> Alcotest.(check string) "task id" "task-999" task_id
    | Ok (Workspace.Updated _) -> Alcotest.fail "missing task was reported updated"
    | Error _ -> Alcotest.fail "missing task returned a storage error")
;;

let test_update_priority_negative () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:5 ~description:"" in
    let result = Workspace.update_priority config ~task_id:"task-001" ~priority:(-1) in
    match result with
    | Ok (Workspace.Updated { new_priority; _ }) ->
      Alcotest.(check int) "negative priority preserved" (-1) new_priority
    | Ok (Workspace.Not_found _) -> Alcotest.fail "updated task was reported missing"
    | Error _ -> Alcotest.fail "negative priority update failed")
;;

let test_update_priority_corrupt_backlog_is_error () =
  with_test_env (fun config ->
    Workspace.write_json config (Workspace.backlog_path config) (`String "corrupt");
    match Workspace.update_priority config ~task_id:"task-001" ~priority:1 with
    | Error (Workspace.Backlog_read_error _) -> ()
    | Ok _ -> Alcotest.fail "corrupt backlog was reported as a successful update"
    | Error _ -> Alcotest.fail "corrupt backlog returned the wrong typed error")
;;

(* ============================================================ *)
(* Cancel Task Tests                                             *)
(* ============================================================ *)

let test_cancel_task_todo () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
    let result =
      Workspace.transition_task_r
config
~agent_name:"claude"
~task_id:"task-001"
~action:Masc_domain.Cancel
~reason:"Not needed"
()
    in
    match result with
    | Ok msg -> Alcotest.(check bool) "cancel success" true (str_contains msg "cancelled")
    | Error _ -> Alcotest.fail "Expected Ok")
;;

let test_cancel_task_claimed_by_self () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
    let _ = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" () in
    let result =
      Workspace.transition_task_r
config
~agent_name:"claude"
~task_id:"task-001"
~action:Masc_domain.Cancel
~reason:"Changed plans"
()
    in
    (match result with
     | Ok _ -> ()
     | Error e -> Alcotest.failf "expected Ok, got %s" (Masc_domain.masc_error_to_string e));
    (* The holder's cancel ends the Task. Read the status the store now holds
       -- the message is prose, and sniffing it for a word is what the typed
       outcome exists to replace. *)
    match
      Workspace.get_tasks_raw config
      |> List.find_opt (fun (task : Masc_domain.task) -> String.equal task.id "task-001")
    with
    | Some { task_status = Masc_domain.Cancelled { cancelled_by; reason; _ }; _ } ->
      Alcotest.(check string) "the holder is the canceller" "claude" cancelled_by;
      Alcotest.(check (option string)) "the reason is recorded" (Some "Changed plans") reason
    | Some task ->
      Alcotest.failf
        "task-001 is %s, not cancelled"
        (Masc_domain.task_status_to_string task.task_status)
    | None -> Alcotest.fail "task-001 not found")
;;

let test_cancel_task_claimed_by_other () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
    let _ = Workspace.claim_task_r config ~agent_name:"gemini" ~task_id:"task-001" () in
    let result =
      Workspace.transition_task_r
config
~agent_name:"claude"
~task_id:"task-001"
~action:Masc_domain.Cancel
~reason:""
()
    in
    match result with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail "Expected Error")
;;

let test_cancel_task_nonexistent () =
  with_test_env (fun config ->
    let result =
      Workspace.transition_task_r
config
~agent_name:"claude"
~task_id:"task-999"
~action:Masc_domain.Cancel
~reason:""
()
    in
    match result with
    | Error (Masc_domain.Task (Masc_domain.Task_error.NotFound _)) -> ()
    | _ -> Alcotest.fail "Expected TaskNotFound")
;;

let test_cancel_done_task () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
    let _ = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" () in
    let _ = transition_done config ~agent_name:"claude" ~task_id:"task-001" ~notes:"" in
    let result =
      Workspace.transition_task_r
config
~agent_name:"claude"
~task_id:"task-001"
~action:Masc_domain.Cancel
~reason:""
()
    in
    match result with
    | Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState _)) -> ()
    | _ -> Alcotest.fail "Expected TaskInvalidState")
;;

(* ============================================================ *)
(* Transition Task Tests                                         *)
(* ============================================================ *)

let test_transition_claim () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
    let result =
      Workspace.transition_task_r
        config
        ~agent_name:"claude"
        ~task_id:"task-001"
        ~action:Masc_domain.Claim
        ()
    in
    match result with
    | Ok msg ->
      Alcotest.(check bool)
        "claim via transition"
        true
        (str_contains msg "todo" && str_contains msg "claimed")
    | Error _ -> Alcotest.fail "Expected Ok")
;;

let test_transition_start () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
    let _ = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" () in
    let result =
      Workspace.transition_task_r
        config
        ~agent_name:"claude"
        ~task_id:"task-001"
        ~action:Masc_domain.Start
        ()
    in
    match result with
    | Ok msg ->
      Alcotest.(check bool) "start via transition" true (str_contains msg "in_progress")
    | Error _ -> Alcotest.fail "Expected Ok")
;;

(* Release from Todo is admitted as a status-preserving no-op
   (workspace_task_lifecycle.ml), so an unclaimed task answers "task-001
   already todo (no-op)" — which also contains "todo".  The old check therefore
   passed whether or not a release happened, and the claim ahead of it was
   discarded with [let _ =], so a silently refused claim looked like success.
   Check the claim, then compare the whole transition message. *)
let test_transition_release () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
    (match
       Workspace.transition_task_r
         config
         ~agent_name:"claude"
         ~task_id:"task-001"
         ~action:Masc_domain.Claim
         ()
     with
     | Ok _ -> ()
     | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err));
    let result =
      Workspace.release_task_r config ~agent_name:"claude" ~task_id:"task-001" ()
    in
    match result with
    | Ok msg ->
      Alcotest.(check string) "release via transition" "task-001 claimed → todo" msg
    | Error _ -> Alcotest.fail "Expected Ok")
;;

let test_transition_release_rejects_non_owner () =
  with_test_env (fun config ->
    let bind_result =
      Workspace.bind_session config ~agent_name:"gemini" ~capabilities:[ "test" ] ()
    in
    Alcotest.(check bool) "second agent bind succeeds" true (contains_check bind_result);
    let claude = find_agent_name_by_prefix config "claude" in
    let gemini = find_agent_name_by_prefix config "gemini" in
    let _ = Workspace.add_task config ~title:"Owned task" ~priority:1 ~description:"" in
    (match Workspace.claim_task_r config ~agent_name:claude ~task_id:"task-001" () with
     | Ok _ -> ()
     | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err));
    (match Workspace.release_task_r config ~agent_name:gemini ~task_id:"task-001" () with
     | Error (Masc_domain.Task (Masc_domain.Task_error.TransitionRejected
         { reason = Current_owner_required _; _ })) -> ()
     | Ok _ -> Alcotest.fail "non-owner released another agent's task"
     | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err));
    assert_claimed_by config "task-001" claude)
;;

let test_operator_task_recovery_requires_exact_owner_and_version () =
  with_test_env (fun config ->
    let claude = find_agent_name_by_prefix config "claude" in
    let _ =
      Workspace.add_task config ~title:"Operator recovery task" ~priority:1 ~description:""
    in
    (match Workspace.claim_task_r config ~agent_name:claude ~task_id:"task-001" () with
     | Ok _ -> ()
     | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err));
    let observed_version = (Workspace.read_backlog config).version in
    (match
       Workspace.recover_owned_task_to_todo_r
         config
         ~operator_actor:"operator"
         ~task_id:"task-001"
         ~expected_assignee:claude
         ~expected_version:(observed_version + 1)
         ~reason:"owner session is irrecoverable"
         ()
     with
     | Error
         (Masc_domain.Task
            (Masc_domain.Task_error.BacklogVersionConflict { expected; actual })) ->
       Alcotest.(check int) "version the operator named" (observed_version + 1) expected;
       Alcotest.(check int) "version the backlog is at" observed_version actual
     | Ok _ -> Alcotest.fail "recovery accepted a stale backlog version"
     | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err));
    assert_claimed_by config "task-001" claude;
    (match
       Workspace.recover_owned_task_to_todo_r
         config
         ~operator_actor:"operator"
         ~task_id:"task-001"
         ~expected_assignee:"different-owner"
         ~expected_version:observed_version
         ~reason:"owner session is irrecoverable"
         ()
     with
     | Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState _)) -> ()
     | Ok _ -> Alcotest.fail "recovery accepted a different persisted owner"
     | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err));
    assert_claimed_by config "task-001" claude;
    let recovered =
      match
        Workspace.recover_owned_task_to_todo_r
          config
          ~operator_actor:"operator"
          ~task_id:"task-001"
          ~expected_assignee:claude
          ~expected_version:observed_version
          ~reason:"owner session is irrecoverable"
          ()
      with
      | Ok recovered -> recovered
      | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err)
    in
    Alcotest.(check string) "recovered task id" "task-001" recovered.task_id;
    Alcotest.(check string) "recovered exact owner" claude recovered.previous_assignee;
    Alcotest.(check int)
      "backlog version advanced exactly once"
      (observed_version + 1)
      recovered.backlog_version;
    let task = task_by_id config "task-001" in
    Alcotest.(check string)
      "recovered task is claimable"
      "todo"
      (Masc_domain.task_status_to_string task.task_status))
;;

let test_transition_release_rejects_name_shape_aliases () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
    let _ = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" () in
    List.iter
      (fun alias ->
         match
           Workspace.release_task_r config ~agent_name:alias ~task_id:"task-001" ()
         with
         | Error (Masc_domain.Task (Masc_domain.Task_error.TransitionRejected
         { reason = Current_owner_required _; _ })) -> ()
         | Ok _ -> Alcotest.failf "name-shape alias %s gained owner authority" alias
         | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e))
      [ "keeper-claude-agent"; "claude-happy-shark" ];
    assert_claimed_by config "task-001" "claude")
;;

let test_transition_release_todo_noop () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
    let result =
      Workspace.release_task_r config ~agent_name:"claude" ~task_id:"task-001" ()
    in
    match result with
    | Ok msg ->
      Alcotest.(check bool) "release todo no-op" true (str_contains msg "already todo")
    | Error _ -> Alcotest.fail "Expected Ok no-op")
;;

let test_transition_invalid () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
    (* Try to start without claiming first *)
    let result =
      Workspace.transition_task_r
        config
        ~agent_name:"claude"
        ~task_id:"task-001"
        ~action:Masc_domain.Start
        ()
    in
    match result with
    | Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState _)) -> ()
    | _ -> Alcotest.fail "Expected TaskInvalidState")
;;

let test_transition_submit_typed_refusals () =
  with_test_env (fun config ->
    ignore (Workspace.add_task config ~title:"Submission ownership" ~priority:1 ~description:"");
    let refuse agent_name =
      Workspace.transition_task_r config ~agent_name ~task_id:"task-001"
        ~action:Masc_domain.Submit_for_verification ~notes:"reviewable evidence" ()
    in
    (match refuse "claude" with
     | Error (Masc_domain.Task (Masc_domain.Task_error.TransitionRejected
         { task_id = "task-001"; requested_agent = "claude"; task_status = Todo
         ; action = Submit_for_verification; reason = Claim_required
         ; valid_next_actions })) ->
       Alcotest.(check bool) "Todo submission offers real lifecycle actions" true
         (valid_next_actions = [ Masc_domain.Claim; Masc_domain.Cancel ])
     | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err)
     | Ok _ -> Alcotest.fail "unclaimed submission was accepted");
    let now = Masc_domain.now_iso () in
    List.iter
      (fun status ->
         update_task config "task-001" (fun task -> { task with task_status = status });
         let before = Workspace.read_backlog config in
         (match refuse "intruder" with
          | Error (Masc_domain.Task (Masc_domain.Task_error.TransitionRejected
              { task_id = "task-001"; requested_agent = "intruder"; task_status
              ; action = Submit_for_verification
              ; reason = Current_owner_required { current_assignee = "claude" }
              ; valid_next_actions = [] })) ->
            Alcotest.(check bool) "refusal describes the authoritative status" true
              (task_status = status)
          | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err)
          | Ok _ -> Alcotest.fail "another actor submitted the holder's work");
         Alcotest.(check bool) "refusal leaves the backlog unchanged" true
           (Workspace.read_backlog config = before))
      [ Masc_domain.Claimed { assignee = "claude"; claimed_at = now }
      ; Masc_domain.InProgress { assignee = "claude"; started_at = now }
      ; Masc_domain.AwaitingVerification
          { assignee = "claude"; started_at = now; submitted_at = now
          ; verification_id = "vrf-held" }
      ])
;;

let test_transition_submit_for_verification_requires_notes () =
  (
    with_test_env (fun config ->
      let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
      let _ = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" () in
      let result =
        Workspace.transition_task_r
          config
          ~agent_name:"claude"
          ~task_id:"task-001"
          ~action:Masc_domain.Submit_for_verification
          ()
      in
      match result with
      | Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState msg)) ->
        Alcotest.(check bool)
          "empty notes rejected"
          true
          (str_contains msg "requires non-empty notes")
      | Ok _ -> Alcotest.fail "Expected empty notes rejection"
      | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e)))
;;

let test_transition_version_mismatch () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
    let observed_version = (Workspace.read_backlog config).version in
    (* Pass wrong expected version *)
    let result =
      Workspace.transition_task_r
        config
        ~agent_name:"claude"
        ~task_id:"task-001"
        ~action:Masc_domain.Claim
        ~expected_version:999
        ()
    in
    match result with
    | Error (Masc_domain.Task
               (Masc_domain.Task_error.BacklogVersionConflict { expected; actual })) ->
      Alcotest.(check int) "requested backlog version" 999 expected;
      Alcotest.(check int) "authoritative backlog version" observed_version actual;
      Alcotest.(check int) "rejected transition did not commit" observed_version
        (Workspace.read_backlog config).version
    | _ -> Alcotest.fail "Expected typed backlog version conflict")
;;

let test_transition_done_idempotent () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
    let _ = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" () in
    let _ =
      transition_done_r config ~agent_name:"claude" ~task_id:"task-001" ~notes:""
    in
    (* Second done call should succeed as no-op *)
    let result =
      transition_done_r config ~agent_name:"claude" ~task_id:"task-001" ~notes:""
    in
    match result with
    | Ok msg -> Alcotest.(check bool) "done idempotent" true (str_contains msg "no-op")
    | Error e ->
      Alcotest.failf
        "Expected Ok (no-op), got error: %s"
        (Masc_domain.masc_error_to_string e))
;;

let test_transition_cancel_idempotent () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
    (* Cancel from Todo (allowed with a stated reason) *)
    let _ =
      Workspace.transition_task_r
        config
        ~agent_name:"claude"
        ~task_id:"task-001"
        ~action:Masc_domain.Cancel
        ~reason:"no longer needed"
        ()
    in
    (* Second cancel call should succeed as no-op *)
    let result =
      Workspace.transition_task_r
        config
        ~agent_name:"claude"
        ~task_id:"task-001"
        ~action:Masc_domain.Cancel
        ()
    in
    match result with
    | Ok msg -> Alcotest.(check bool) "cancel idempotent" true (str_contains msg "no-op")
    | Error e ->
      Alcotest.failf
        "Expected Ok (no-op), got error: %s"
        (Masc_domain.masc_error_to_string e))
;;

(* ============================================================ *)
(* Observability Tests                                           *)
(* ============================================================ *)

let test_join_leave_emit_observability () =
  with_test_env (fun config ->
    let before_seq = latest_ring_seq () in
    let join_result =
      Workspace.bind_session config ~agent_name:"gemini" ~capabilities:[ "review" ] ()
    in
    Alcotest.(check bool) "join succeeds" true (contains_check join_result);
    let gemini = find_agent_name_by_prefix config "gemini" in
    let leave_result = Workspace.end_session config ~agent_name:gemini in
    Alcotest.(check bool) "leave succeeds" true (contains_check leave_result);
    let audit_entries = Masc_test_deps.Audit_rows.read config in
    Alcotest.(check bool)
      "audit join recorded"
      true
      (audit_has_entry
         audit_entries
         ~agent_id:gemini
         ~action:(Audit_log.Custom "agent_session_bound")
         ~details:[ "event_family", "agent_lifecycle"; "event_kind", "session_bound" ]);
    Alcotest.(check bool)
      "audit leave recorded"
      true
      (audit_has_entry
         audit_entries
         ~agent_id:gemini
         ~action:(Audit_log.Custom "agent_session_ended")
         ~details:[ "event_family", "agent_lifecycle"; "event_kind", "session_ended" ]);
    let telemetry_events = Telemetry_eio.read_all_events config in
    let has_bound =
      List.exists
        (fun (entry : Telemetry_eio.event_record) ->
           match entry.event with
           | Telemetry_eio.Agent_session_bound { agent_id; _ } -> String.equal agent_id gemini
           | _ -> false)
        telemetry_events
    in
    let has_left =
      List.exists
        (fun (entry : Telemetry_eio.event_record) ->
           match entry.event with
           | Telemetry_eio.Agent_unbound { agent_id; reason } ->
             String.equal agent_id gemini && String.equal reason "session_ended"
           | _ -> false)
        telemetry_events
    in
    Alcotest.(check bool) "telemetry session bound recorded" true has_bound;
    Alcotest.(check bool) "telemetry leave recorded" true has_left;
    let ring_entries =
      Log.Ring.recent ~limit:50 ~module_filter:"Workspace" ~since_seq:before_seq ()
    in
    Alcotest.(check bool)
      "ring join recorded"
      true
      (ring_has_entry
         ring_entries
         ~details:
           [ "event_family", "agent_lifecycle"; "event_kind", "session_bound"; "agent_id", gemini ]);
    Alcotest.(check bool)
      "ring leave recorded"
      true
      (ring_has_entry
         ring_entries
         ~details:
           [ "event_family", "agent_lifecycle"
           ; "event_kind", "session_ended"
           ; "agent_id", gemini
           ]))
;;

let test_terminal_telemetry_preserves_duration_coverage () =
  with_test_env (fun config ->
    let agent_name = "timing-keeper" and at = "2026-01-01T00:00:00Z" in
    let start = Option.get (Masc_domain.parse_iso8601_opt at) in
    let observe task_id action from_status to_status now =
      let duration_ms = Workspace_task_classify.task_duration_ms_since ~now from_status in
      (Atomic.get Workspace_hooks.observe_task_fn) config
        (Workspace_hooks.Task_moved
           { task_id; agent_name; action; from_status; to_status; notes = None; reason = None
           ; handoff = None; duration_ms; authority = None })
    in
    let active = Masc_domain.InProgress { assignee = agent_name; started_at = at } in
    let submitted = Masc_domain.AwaitingVerification
      { assignee = agent_name; started_at = at; submitted_at = at; verification_id = "proof" } in
    let cancelled = Masc_domain.Cancelled
      { cancelled_by = agent_name; cancelled_at = "2025-12-31T23:59:59Z"; reason = None } in
    let done_at completed_at = Masc_domain.Done { assignee = agent_name; completed_at; notes = None } in
    observe "a-clock-reversed" Cancel active cancelled (start -. 1.0);
    observe "b-same-clock" Done_action submitted (done_at at) start;
    observe "c-measured" Done_action submitted (done_at "2026-01-01T00:00:02Z") (start +. 2.);
    let readings = Telemetry_eio.read_all_events config |> List.filter_map
      (fun (row : Telemetry_eio.event_record) -> match row.event with
        | Task_completed { task_id; duration_ms; success }
          when List.mem task_id ["a-clock-reversed"; "b-same-clock"; "c-measured"] ->
          Some (task_id, (success, duration_ms))
        | _ -> None) |> List.sort compare in
    Alcotest.(check (list (pair string (pair bool (option int))))) "recorded terminal outcomes and elapsed time"
      ["a-clock-reversed", (false, None); "b-same-clock", (true, Some 0);
       "c-measured", (true, Some 2000)] readings)
;;

let test_task_transitions_emit_observability () =
  with_test_env (fun config ->
    let before_seq = latest_ring_seq () in
    let claude = find_agent_name_by_prefix config "claude" in
    let _ = Workspace.add_task config ~title:"Observed Task" ~priority:1 ~description:"" in
    (match Workspace.claim_task_r config ~agent_name:claude ~task_id:"task-001" () with
     | Ok _ -> ()
     | Error err ->
       Alcotest.failf "claim_task_r failed: %s" (Masc_domain.show_masc_error err));
    (match
       Workspace.transition_task_r
         config
         ~agent_name:claude
         ~task_id:"task-001"
         ~action:Masc_domain.Start
         ()
     with
     | Ok _ -> ()
     | Error err ->
       Alcotest.failf
         "transition_task_r start failed: %s"
         (Masc_domain.show_masc_error err));
    (match
       transition_done_r config ~agent_name:claude ~task_id:"task-001" ~notes:"done"
     with
     | Ok _ -> ()
     | Error err ->
       Alcotest.failf
         "transition_task_r done failed: %s"
         (Masc_domain.show_masc_error err));
    let audit_entries = Masc_test_deps.Audit_rows.read config in
    Alcotest.(check bool)
      "audit claim recorded"
      true
      (audit_has_entry
         audit_entries
         ~agent_id:claude
         ~action:Audit_log.ClaimTask
         ~details:
           [ "event_family", "task_transition"
           ; "transition", "claim"
           ; "task_id", "task-001"
           ]);
    Alcotest.(check bool)
      "audit start recorded"
      true
      (audit_has_entry
         audit_entries
         ~agent_id:claude
         ~action:Audit_log.StartTask
         ~details:
           [ "event_family", "task_transition"
           ; "transition", "start"
           ; "task_id", "task-001"
           ]);
    Alcotest.(check bool)
      "audit submission recorded"
      true
      (audit_has_entry
         audit_entries
         ~agent_id:claude
         ~action:(Audit_log.Custom "task_submit_for_verification")
         ~details:
           [ "event_family", "task_transition"
           ; "transition", "submit_for_verification"
           ; "task_id", "task-001"
           ]);
    Alcotest.(check bool)
      "completion records the assignee and the operator who approved it"
      true
      (audit_has_entry
         audit_entries
         ~agent_id:claude
         ~action:Audit_log.DoneTask
         ~details:
           [ "event_family", "task_transition"
           ; "transition", "done"
           ; "task_id", "task-001"
           ; "authority", "operator-test"
           ]);
    Alcotest.(check bool)
      "no approval is synthesised for a done transition"
      false
      (List.exists
         (Masc_test_deps.Audit_rows.has_action (Audit_log.Custom "task_approve"))
         audit_entries);
    let telemetry_events = Telemetry_eio.read_all_events config in
    let has_started =
      List.exists
        (fun (entry : Telemetry_eio.event_record) ->
           match entry.event with
           | Telemetry_eio.Task_started { task_id; agent_id } ->
             String.equal task_id "task-001" && String.equal agent_id claude
           | _ -> false)
        telemetry_events
    in
    let has_completed =
      List.exists
        (fun (entry : Telemetry_eio.event_record) ->
           match entry.event with
           | Telemetry_eio.Task_completed { task_id; success; _ } ->
             String.equal task_id "task-001" && success
           | _ -> false)
        telemetry_events
    in
    Alcotest.(check bool) "telemetry start recorded" true has_started;
    Alcotest.(check bool) "telemetry completion recorded" true has_completed;
    let ring_entries =
      Log.Ring.recent ~limit:50 ~module_filter:"Task" ~since_seq:before_seq ()
    in
    Alcotest.(check bool)
      "ring claim recorded"
      true
      (ring_has_entry
         ring_entries
         ~details:
           [ "event_family", "task_transition"
           ; "transition", "claim"
           ; "task_id", "task-001"
           ]);
    Alcotest.(check bool)
      "ring start recorded"
      true
      (ring_has_entry
         ring_entries
         ~details:
           [ "event_family", "task_transition"
           ; "transition", "start"
           ; "task_id", "task-001"
           ]);
    (* A verdict-produced Done is observed as the Done it is; "approve" was
       never a [task_action] and so never a transition value. The authority
       rides in the details, not in the transition name. *)
    Alcotest.(check bool)
      "ring completion recorded"
      true
      (ring_has_entry
         ring_entries
         ~details:
           [ "event_family", "task_transition"
           ; "transition", "done"
           ; "task_id", "task-001"
           ]))
;;

let test_task_activity_uses_explicit_actor_kind () =
  with_test_env (fun config ->
    let previous = Atomic.get Workspace_hooks.activity_emit_fn in
    let emitted = ref [] in
    Fun.protect
      ~finally:(fun () -> Atomic.set Workspace_hooks.activity_emit_fn previous)
      (fun () ->
         Atomic.set
           Workspace_hooks.activity_emit_fn
           (fun _config ~actor ?subject:_ ~kind ~payload:_ ~tags:_ () ->
              emitted := (actor.Workspace_hooks.kind, actor.id, kind) :: !emitted);
         let agent_name = "keeper-spoof-agent" in
         let bind_result =
           Workspace.bind_session config ~agent_name ~capabilities:[ "test" ] ()
         in
         Alcotest.(check bool) "agent bind succeeds" true (contains_check bind_result);
         let _ =
           Workspace.add_task
             config
             ~title:"Actor boundary task"
             ~priority:1
             ~description:""
         in
         (match Workspace.claim_task_r config ~agent_name ~task_id:"task-001" () with
          | Ok _ -> ()
          | Error err ->
            Alcotest.failf "claim_task_r failed: %s" (Masc_domain.show_masc_error err));
         (match
            Workspace.link_task_execution_artifacts_r
              config
              ~task_id:"task-001"
              ~session_id:"session-actor-boundary"
              ()
          with
          | Ok _ -> ()
          | Error err ->
            Alcotest.failf
              "link_task_execution_artifacts_r failed: %s"
              (Masc_domain.show_masc_error err));
         let has_event ~actor_kind ~actor_id ~event_kind =
           List.exists
             (fun (actual_kind, actual_id, actual_event) ->
                String.equal actual_kind actor_kind
                && String.equal actual_id actor_id
                && String.equal actual_event event_kind)
             !emitted
         in
         Alcotest.(check bool)
           "agent mutation emits agent actor"
           true
           (has_event
              ~actor_kind:"agent"
              ~actor_id:agent_name
              ~event_kind:(Event_kind.Task.to_string Event_kind.Task.Claimed));
         Alcotest.(check bool)
           "system mutation emits explicit system actor"
           true
           (has_event
              ~actor_kind:"system"
              ~actor_id:"system"
              ~event_kind:(Event_kind.Task.to_string Event_kind.Task.Linked))))
;;

let test_transition_done_from_claimed_emits_observability () =
  with_test_env (fun config ->
    let before_seq = latest_ring_seq () in
    let claude = find_agent_name_by_prefix config "claude" in
    let _ =
      Workspace.add_task config ~title:"Claimed Done Task" ~priority:1 ~description:""
    in
    let claim_result = Workspace.claim_task_r config ~agent_name:claude ~task_id:"task-001" () in
    Alcotest.(check bool) "claim succeeds" true (Result.is_ok claim_result);
    let done_result =
      transition_done
        config
        ~agent_name:claude
        ~task_id:"task-001"
        ~notes:"claim-to-done path"
    in
    Alcotest.(check bool) "claimed done succeeds" true (contains_check done_result);
    let audit_entries = Masc_test_deps.Audit_rows.read config in
    (* The done transition is recorded under the acting agent. Nothing
       synthesises a board-keeper approval: [Approve] is not a task action
       ([Masc_domain.task_action] is Claim | Start | Done_action | Cancel |
       Release | Submit_for_verification), and [task_action_of_transition] maps
       every one of them, so [Custom "task_approve"] has no producer. Asserting
       its absence alongside the real entry keeps a re-introduced self-approval
       failing here, which is the boundary types_core.ml states as "A Keeper is
       not a verifier". *)
    Alcotest.(check bool)
      "audit submission recorded"
      true
      (audit_has_entry
         audit_entries
         ~agent_id:claude
         ~action:(Audit_log.Custom "task_submit_for_verification")
         ~details:
           [ "event_family", "task_transition"
           ; "transition", "submit_for_verification"
           ; "task_id", "task-001"
           ]);
    Alcotest.(check bool)
      "no approval is synthesised for a done transition"
      false
      (List.exists
         (Masc_test_deps.Audit_rows.has_action (Audit_log.Custom "task_approve"))
         audit_entries);
    let telemetry_events = Telemetry_eio.read_all_events config in
    let has_completed =
      List.exists
        (fun (entry : Telemetry_eio.event_record) ->
           match entry.event with
           | Telemetry_eio.Task_completed { task_id; success; _ } ->
             String.equal task_id "task-001" && success
           | _ -> false)
        telemetry_events
    in
    Alcotest.(check bool) "claimed done telemetry completion recorded" true has_completed;
    let ring_entries =
      Log.Ring.recent ~limit:50 ~module_filter:"Task" ~since_seq:before_seq ()
    in
    Alcotest.(check bool)
      "claimed task ring completion recorded"
      true
      (ring_has_entry
         ring_entries
         ~details:
           [ "event_family", "task_transition"
           ; "transition", "done"
           ; "task_id", "task-001"
           ]))
;;

let test_claim_next_while_holding_does_not_emit_release_observability () =
  with_test_env (fun config ->
    let before_seq = latest_ring_seq () in
    let claude = find_agent_name_by_prefix config "claude" in
    let _ = Workspace.add_task config ~title:"First" ~priority:1 ~description:"" in
    let _ = Workspace.add_task config ~title:"Second" ~priority:2 ~description:"" in
    (match Workspace.claim_next_r config ~agent_name:claude () with
     | Workspace.Claim_next_claimed _ -> ()
     | _ -> Alcotest.fail "expected first claim_next_r to succeed");
    (match Workspace.claim_next_r config ~agent_name:claude () with
     | Workspace.Claim_next_claimed { task_id; _ } ->
       Alcotest.(check string) "claims the next task" "task-002" task_id
     | _ -> Alcotest.fail "expected a second claim from claim_next_r");
    let audit_entries = Masc_test_deps.Audit_rows.read config in
    Alcotest.(check bool)
      "audit release not recorded"
      false
      (audit_has_entry
         audit_entries
         ~agent_id:claude
         ~action:Audit_log.ReleaseTask
         ~details:
           [ "event_family", "task_transition"
           ; "transition", "release"
           ; "task_id", "task-001"
           ]);
    let ring_entries =
      Log.Ring.recent ~limit:50 ~module_filter:"Task" ~since_seq:before_seq ()
    in
    Alcotest.(check bool)
      "ring release not recorded"
      false
      (ring_has_entry
         ring_entries
         ~details:
           [ "event_family", "task_transition"
           ; "transition", "release"
           ; "task_id", "task-001"
           ]))
;;

(* ============================================================ *)
(* Raw Data Accessor Tests                                       *)
(* ============================================================ *)

let test_get_tasks_raw () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Task 1" ~priority:1 ~description:"" in
    let _ = Workspace.add_task config ~title:"Task 2" ~priority:2 ~description:"" in
    let tasks = Workspace.get_tasks_raw config in
    Alcotest.(check int) "two tasks" 2 (List.length tasks))
;;

let test_get_tasks_raw_empty () =
  with_test_env (fun config ->
    let tasks = Workspace.get_tasks_raw config in
    Alcotest.(check int) "no tasks" 0 (List.length tasks))
;;

let test_get_agents_raw () =
  with_test_env (fun config ->
    let _ = Workspace.bind_session config ~agent_name:"gemini" ~capabilities:[ "test" ] () in
    let agents : Masc_domain.agent list = Workspace.get_agents_raw config in
    (* claude from init + gemini *)
    Alcotest.(check bool) "at least 2 agents" true (List.length agents >= 2))
;;

let remove_agent_files config =
  let dir = Workspace.agents_dir config in
  if Sys.file_exists dir
  then
    Sys.readdir dir
    |> Array.iter (fun name ->
      if Filename.check_suffix name ".json" then Sys.remove (Filename.concat dir name))
;;

let runtime_agent ?(status = Masc_domain.Active) name : Masc_domain.agent =
  let now = Masc_domain.now_iso () in
  let meta : Masc_domain.agent_meta =
    { session_id = "runtime-hook:" ^ name
    ; agent_type = "keeper"
    ; pid = None
    ; hostname = None
    ; tty = None
    ; parent_task = None
    ; keeper_name = Some name
    ; keeper_id = None
    }
  in
  { id = None
  ; name
  ; agent_type = "keeper"
  ; status
  ; capabilities = []
  ; current_task = None
  ; session_bound_at = now
  ; last_seen = now
  ; meta = Some meta
  }
;;

let test_get_active_agents_falls_back_to_state_when_agent_files_missing () =
  with_test_env (fun config ->
    let state = Workspace.read_state config in
    Workspace.write_state
      config
      { state with active_agents = [ "keeper-albini-agent"; ""; "keeper-albini-agent" ] };
    remove_agent_files config;
    let agents = Workspace.get_active_agents config in
    match agents with
    | [ agent ] ->
      Alcotest.(check string) "agent name" "keeper-albini-agent" agent.name;
      Alcotest.(check string) "agent type" "workspace-state" agent.agent_type;
      Alcotest.(check string)
        "agent status"
        "active"
        (Masc_domain.agent_status_to_string agent.status);
      (match agent.meta with
       | Some meta ->
         Alcotest.(check string)
           "synthetic session id"
           "workspace-state:keeper-albini-agent"
           meta.session_id
       | None -> Alcotest.fail "expected synthetic agent meta")
    | _ -> Alcotest.failf "expected one state-backed agent, got %d" (List.length agents))
;;

let test_get_active_agents_merges_state_with_file_backed_agents () =
  with_test_env (fun config ->
    let file_agent =
      match Workspace.get_active_agents config with
      | [ agent ] -> agent
      | agents -> Alcotest.failf "expected one file-backed agent, got %d" (List.length agents)
    in
    let state = Workspace.read_state config in
    Workspace.write_state
      config
      { state with
        active_agents =
          [ file_agent.name
          ; "keeper-state-only-agent"
          ; ""
          ; "keeper-state-only-agent"
          ]
      };
    let agents = Workspace.get_active_agents config in
    let names = List.map (fun (agent : Masc_domain.agent) -> agent.name) agents in
    Alcotest.(check bool)
      "keeps file-backed agent"
      true
      (List.exists (String.equal file_agent.name) names);
    Alcotest.(check bool)
      "adds state-only agent"
      true
      (List.exists (String.equal "keeper-state-only-agent") names);
    Alcotest.(check int) "deduped active agents" 2 (List.length agents);
    let output = Workspace.status config in
    Alcotest.(check bool)
      "direct status includes state-only agent"
      true
      (str_contains output "keeper-state-only-agent → idle"))
;;

(* A roster read that fails answers with an empty list, which is the same
   answer as "nobody is up". Before this the difference lived only in a log
   line, so a status screen showed a short roster and said nothing. *)
let test_roster_read_failure_is_reported_beside_the_roster () =
  with_test_env (fun config ->
    let previous = Atomic.get Workspace_hooks.runtime_agents_fn in
    Fun.protect
      ~finally:(fun () -> Atomic.set Workspace_hooks.runtime_agents_fn previous)
      (fun () ->
        Atomic.set Workspace_hooks.runtime_agents_fn (fun _ ->
          failwith "roster source is down");
        let agents, failures = Workspace.get_active_agents_observed config in
        Alcotest.(check bool)
          "the read that failed is named"
          true
          (List.exists
             (fun failure -> str_contains failure "roster source is down")
             failures);
        Alcotest.(check bool)
          "the sources that answered still answer"
          true
          (List.length agents >= 0);
        Atomic.set Workspace_hooks.runtime_agents_fn (fun _ -> []);
        let _, no_failures = Workspace.get_active_agents_observed config in
        Alcotest.(check (list string))
          "an empty roster that did not fail names nothing"
          []
          no_failures)
    )
;;

(* A keeper surface refuses two different things with one sentence: a keeper
   that is gone, and a name that was never a keeper. The reader acts
   differently on each — the first is worth looking for, the second is not. *)
let test_refusal_says_whether_the_name_is_an_agent () =
  with_test_env (fun config ->
    let previous = Atomic.get Workspace_hooks.runtime_agents_fn in
    Fun.protect
      ~finally:(fun () -> Atomic.set Workspace_hooks.runtime_agents_fn previous)
      (fun () ->
        Atomic.set Workspace_hooks.runtime_agents_fn (fun hook_config ->
          if String.equal hook_config.base_path config.base_path
          then [ runtime_agent "an-agent-not-a-keeper" ]
          else []);
        let agent_detail =
          Masc.Keeper_turn_setup.keeper_absent_detail
            ~config
            "an-agent-not-a-keeper"
        in
        Alcotest.(check bool)
          "a name the roster knows is named as an agent"
          true
          (str_contains agent_detail "is an agent, not a keeper");
        let unknown_detail =
          Masc.Keeper_turn_setup.keeper_absent_detail
            ~config
            "nobody-knows-this-name"
        in
        Alcotest.(check bool)
          "a name nobody knows stays a keeper that was not found"
          true
          (str_contains unknown_detail "keeper not found");
        Alcotest.(check bool)
          "and it is not called an agent"
          false
          (str_contains unknown_detail "is an agent"))
    )
;;

(* A refusal for a name that is no keeper lists the keepers the surface would
   have accepted, so the caller's next call names one of them. *)
let test_absent_roster_clause_is_empty_without_names () =
  Alcotest.(check string)
    "no registered keeper, no clause: the refusal reads as it did"
    ""
    (Masc.Keeper_turn_setup.absent_roster_clause [])
;;

let test_absent_roster_clause_sorts_and_drops_repeats () =
  Alcotest.(check string)
    "names come sorted and once each"
    "; registered keepers: alpha, beta, gamma"
    (Masc.Keeper_turn_setup.absent_roster_clause [ "gamma"; "alpha"; "beta"; "alpha" ])
;;

let test_absent_roster_clause_stops_at_the_limit_and_counts_the_rest () =
  let limit = Masc.Keeper_turn_setup.absent_roster_name_limit in
  let names = List.init (limit + 5) (fun index -> Printf.sprintf "keeper-%03d" index) in
  let clause = Masc.Keeper_turn_setup.absent_roster_clause names in
  Alcotest.(check bool)
    "the last name that fits is listed"
    true
    (str_contains clause (Printf.sprintf "keeper-%03d" (limit - 1)));
  Alcotest.(check bool)
    "the first name past the limit is not"
    false
    (str_contains clause (Printf.sprintf "keeper-%03d" limit));
  Alcotest.(check bool)
    "the clause says how many were left out and where the rest are"
    true
    (str_contains clause "(+5 more, masc_keeper_list lists them all)");
  let exactly_limit = List.init limit (fun index -> Printf.sprintf "keeper-%03d" index) in
  Alcotest.(check bool)
    "a roster of exactly the limit says nothing was left out"
    false
    (str_contains (Masc.Keeper_turn_setup.absent_roster_clause exactly_limit) "more")
;;

let test_get_active_agents_filters_inactive_runtime_agents () =
  with_test_env (fun config ->
    let previous = Atomic.get Workspace_hooks.runtime_agents_fn in
    Fun.protect
      ~finally:(fun () -> Atomic.set Workspace_hooks.runtime_agents_fn previous)
      (fun () ->
        Atomic.set Workspace_hooks.runtime_agents_fn (fun hook_config ->
          if String.equal hook_config.base_path config.base_path
          then
            [ runtime_agent "keeper-runtime-active-agent"
            ; runtime_agent ~status:Masc_domain.Inactive "keeper-runtime-inactive-agent"
            ]
          else []);
        let agents = Workspace.get_active_agents config in
        let names = List.map (fun (agent : Masc_domain.agent) -> agent.name) agents in
        Alcotest.(check bool)
          "keeps active runtime agent"
          true
          (List.exists (String.equal "keeper-runtime-active-agent") names);
        Alcotest.(check bool)
          "filters inactive runtime agent"
          false
          (List.exists (String.equal "keeper-runtime-inactive-agent") names);
        let output = Workspace.status config in
        Alcotest.(check bool)
          "direct status hides inactive runtime agent"
          false
          (str_contains output "keeper-runtime-inactive-agent")))
;;

let test_get_messages_raw () =
  with_test_env (fun config ->
    let _ = Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content:"Message 1" in
    let _ = Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content:"Message 2" in
    let msgs = Workspace.get_messages_raw config ~since_seq:0 ~limit:10 in
    Alcotest.(check bool) "has messages" true (List.length msgs >= 2))
;;

let test_is_agent_session_bound () =
  with_test_env (fun config ->
    (* claude is bound from init *)
    (* Note: agent names are auto-generated with nicknames, so we check by type prefix *)
    let agents : Masc_domain.agent list = Workspace.get_agents_raw config in
    let has_agent =
      List.exists
        (fun (a : Masc_domain.agent) ->
           String.length a.name >= 6 && String.sub a.name 0 6 = "claude")
        agents
    in
    Alcotest.(check bool) "claude is joined" true has_agent)
;;

(* ============================================================ *)
(* Done Transition Result Variant Tests                          *)
(* ============================================================ *)

let test_transition_done_r_success () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
    let _ = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" () in
    let result =
      transition_done_r config ~agent_name:"claude" ~task_id:"task-001" ~notes:"Done!"
    in
    match result with
    | Ok msg -> Alcotest.(check bool) "done success" true (contains_check msg)
    | Error _ -> Alcotest.fail "Expected Ok")
;;

let test_transition_done_r_not_claimed () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
    match transition_done_r config ~agent_name:"claude" ~task_id:"task-001" ~notes:"" with
    | Error (Masc_domain.Task (Masc_domain.Task_error.TransitionRejected
        { reason = Claim_required; task_status = Todo; _ })) -> ()
    | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err)
    | Ok _ -> Alcotest.fail "unclaimed completion was accepted")
;;

let test_transition_done_r_not_found () =
  with_test_env (fun config ->
    let result =
      transition_done_r config ~agent_name:"claude" ~task_id:"task-999" ~notes:""
    in
    match result with
    | Error (Masc_domain.Task (Masc_domain.Task_error.NotFound _)) -> ()
    | _ -> Alcotest.fail "Expected TaskNotFound")
;;

let test_claim_task_r_success () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
    let result = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" () in
    match result with
    | Ok message -> Alcotest.(check bool) "claim success" true (str_contains message "claimed")
    | Error _ -> Alcotest.fail "Expected Ok")
;;

let test_claim_task_r_blocks_done_default_policy () =
  with_test_env (fun config ->
    let _ =
      Workspace.add_task config ~title:"Completed default-policy task" ~priority:1 ~description:""
    in
    update_task config "task-001" (fun (t : Masc_domain.task) ->
      { t with task_status = done_status "prior-agent" });
    match Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" () with
    | Error _ ->
      let task = task_by_id config "task-001" in
      Alcotest.(check string)
        "default completed task stays terminal"
        "done"
        (Masc_domain.task_status_to_string task.task_status)
    | Ok _ -> Alcotest.fail "completed default-policy task must not be claimable")
;;

let test_claim_task_r_already_claimed () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
    let _ = Workspace.claim_task_r config ~agent_name:"gemini" ~task_id:"task-001" () in
    let result = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" () in
    match result with
    | Error (Masc_domain.Task (Masc_domain.Task_error.AlreadyClaimed _)) -> ()
    | _ -> Alcotest.fail "Expected TaskAlreadyClaimed")
;;

let test_claim_task_r_cancelled_is_terminal () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Cancelled task" ~priority:1 ~description:"" in
    update_task config "task-001" (fun (t : Masc_domain.task) ->
      { t with
        task_status =
          Masc_domain.Cancelled
            { cancelled_by = "alice"
            ; cancelled_at = "2026-07-13T00:00:00Z"
            ; reason = Some "withdrawn"
            }
      });
    List.iter
      (fun caller ->
         match Workspace.claim_task_r config ~agent_name:caller ~task_id:"task-001" () with
         | Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState detail)) ->
           Alcotest.(check bool)
             (caller ^ ": mentions cancelled")
             true
             (str_contains detail "cancelled");
           Alcotest.(check bool)
             (caller ^ ": mentions terminal")
             true
             (str_contains detail "terminal");
           Alcotest.(check bool)
             (caller ^ ": does not claim owned by canceller")
             false
             (str_contains detail "currently owned by")
         | Error err ->
           Alcotest.failf "%s: expected InvalidState, got %s"
             caller (Masc_domain.masc_error_to_string err)
         | Ok _ ->
           Alcotest.failf "%s: cancelled task must not be claimable" caller)
      [ "bob"; "alice" ];
    let task = task_by_id config "task-001" in
    Alcotest.(check string)
      "cancelled task stays cancelled"
      "cancelled"
      (Masc_domain.task_status_to_string task.task_status))
;;

(* ============================================================ *)
(* GC (Garbage Collection) Tests                                 *)
(* ============================================================ *)

let test_gc_no_cleanup_needed () =
  with_test_env (fun config ->
    let result = Workspace.gc config ~days:30 () in
    Alcotest.(check bool) "gc result has content" true (String.length result > 0);
    Alcotest.(check bool)
      "no terminal task archive"
      true
      (str_contains result "No terminal tasks to archive"))
;;

let test_gc_with_tasks () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Recent Task" ~priority:1 ~description:"" in
    let result = Workspace.gc config ~days:1 () in
    Alcotest.(check bool) "gc with recent task" true (String.length result > 0))
;;

(* Well before any [days]-based cutoff so [is_old] is true for these tasks. *)
let gc_ancient_ts = "2020-01-01T00:00:00Z"

let gc_make_task ~id ~created_at ~status : Masc_domain.task =
  { id
  ; title = "GC " ^ id
  ; description = ""
  ; task_status = status
  ; priority = 1
  ; files = []
  ; created_at
  ; created_by = None
  ; predecessor_task_id = None
  ; contract = None
  ; handoff_context = None
  ; cycle_count = 0
  ; flaw_rejections = []
  ; execution_links = Masc_domain.no_execution_links
  }
;;

let gc_backlog_has config task_id =
  List.exists
    (fun (t : Masc_domain.task) -> String.equal t.id task_id)
    (Workspace.read_backlog config).tasks
;;

(* A test that seeds the archive wants the seed to have landed. *)
let append_archive config tasks =
  match Workspace.append_archive_tasks config tasks with
  | Ok () -> ()
  | Error detail -> Alcotest.fail ("seeding the archive failed: " ^ detail)
;;

let gc_message_path_with_content config content =
  let messages_dir = Workspace.messages_dir config in
  let matching_paths =
    Sys.readdir messages_dir
    |> Array.to_list
    |> List.filter_map (fun name ->
      let path = Filename.concat messages_dir name in
      match Workspace.read_json config path with
      | `Assoc fields ->
        (match List.assoc_opt "content" fields with
         | Some (`String actual) when String.equal actual content -> Some path
         | _ -> None)
      | _ -> None)
  in
  match matching_paths with
  | [ path ] -> path
  | paths ->
    Alcotest.failf
      "expected one message with content %S, got %d"
      content
      (List.length paths)
;;

let gc_backdate_message config ~content =
  let path = gc_message_path_with_content config content in
  let json = Workspace.read_json config path in
  let updated =
    match json with
    | `Assoc fields ->
      `Assoc (("timestamp", `String gc_ancient_ts) :: List.remove_assoc "timestamp" fields)
    | _ -> Alcotest.fail "expected message object"
  in
  Workspace.write_json config path updated;
  path
;;

(* An old AwaitingVerification obligation must survive GC in the live backlog:
   verdict commit and dashboard verification read the live backlog only, so
   archiving strands its resolution path (task-1537 incident). *)
let test_gc_preserves_awaiting_verification () =
  with_test_env (fun config ->
    let task =
      gc_make_task
        ~id:"task-900"
        ~created_at:gc_ancient_ts
        ~status:
          (Masc_domain.AwaitingVerification
             { assignee = "claude"
             ; started_at = gc_ancient_ts
             ; submitted_at = gc_ancient_ts
             ; verification_id = "verif-900"
             })
    in
    write_tasks config [ task ];
    let _ = Workspace.gc config ~days:1 () in
    Alcotest.(check bool)
      "awaiting_verification obligation kept in live backlog"
      true
      (gc_backlog_has config "task-900");
    Alcotest.(check bool)
      "awaiting_verification obligation not archived"
      false
      (List.mem 900 (Workspace.read_archive_task_ids config)))
;;

(* Age is counted from when a task ended. A task opened long ago and
   finished just now is one of today's completions: archiving it by its
   creation time dropped it from the Overview's done counts, which read the
   live backlog. *)
let test_gc_ages_a_task_by_when_it_ended () =
  with_test_env (fun config ->
    let now = Masc_domain.iso8601_of_unix_seconds (Time_compat.now ()) in
    let done_at completed_at =
      Masc_domain.Done { assignee = "claude"; completed_at; notes = None }
    in
    let fresh =
      gc_make_task ~id:"task-910" ~created_at:gc_ancient_ts ~status:(done_at now)
    in
    let stale =
      gc_make_task ~id:"task-911" ~created_at:gc_ancient_ts ~status:(done_at gc_ancient_ts)
    in
    write_tasks config [ fresh; stale ];
    let _ = Workspace.gc config ~days:7 () in
    Alcotest.(check bool) "an old task finished now stays live" true
      (gc_backlog_has config "task-910");
    Alcotest.(check bool) "a task that ended long ago is archived" true
      (List.mem 911 (Workspace.read_archive_task_ids config)))
;;

(* Self-healing: a non-terminal task stranded in the archive (the pre-fix
   symptom) is pulled back into the live backlog on the next GC pass. *)
let test_gc_restores_orphaned_nonterminal_from_archive () =
  with_test_env (fun config ->
    let orphan =
      gc_make_task
        ~id:"task-901"
        ~created_at:gc_ancient_ts
        ~status:
          (Masc_domain.AwaitingVerification
             { assignee = "claude"
             ; started_at = gc_ancient_ts
             ; submitted_at = gc_ancient_ts
             ; verification_id = "verif-901"
             })
    in
    (* Simulate the orphaning a buggy GC pass produced: obligation lives in the
       archive only, absent from the backlog. *)
    append_archive config [ orphan ];
    Alcotest.(check bool)
      "precondition: orphan not yet in backlog"
      false
      (gc_backlog_has config "task-901");
    let _ = Workspace.gc config ~days:1 () in
    Alcotest.(check bool)
      "orphaned obligation restored to live backlog"
      true
      (gc_backlog_has config "task-901");
    Alcotest.(check bool)
      "restored obligation removed from archive"
      false
      (List.mem 901 (Workspace.read_archive_task_ids config)))
;;

(* The restore is reported as one activity event on the task. Readers decode
   task kinds through [Event_kind.Task.of_string]; a kind written outside that
   type reaches them as an unknown string (#42832). The wire name stays what
   stored activity rows already carry. *)
let test_gc_restore_reports_a_task_kind_readers_parse () =
  with_test_env (fun config ->
    let orphan =
      gc_make_task
        ~id:"task-905"
        ~created_at:gc_ancient_ts
        ~status:
          (Masc_domain.AwaitingVerification
             { assignee = "claude"
             ; started_at = gc_ancient_ts
             ; submitted_at = gc_ancient_ts
             ; verification_id = "verif-905"
             })
    in
    append_archive config [ orphan ];
    let previous = Atomic.get Workspace_hooks.activity_emit_fn in
    let emitted = ref [] in
    Fun.protect
      ~finally:(fun () -> Atomic.set Workspace_hooks.activity_emit_fn previous)
      (fun () ->
         Atomic.set
           Workspace_hooks.activity_emit_fn
           (fun _config ~actor:_ ?subject ~kind ~payload:_ ~tags:_ () ->
              emitted := (subject, kind) :: !emitted);
         let _ = Workspace.gc config ~days:1 () in
         ());
    let task_kinds =
      List.filter_map
        (fun (subject, kind) ->
           match subject with
           | Some (entity : Workspace_hooks.activity_entity)
             when String.equal entity.kind "task" && String.equal entity.id "task-905" ->
             Some kind
           | Some _ | None -> None)
        !emitted
    in
    Alcotest.(check (list string))
      "one restore event on the task, under the stored wire name"
      [ "task.restored_from_archive" ]
      task_kinds;
    Alcotest.(check bool)
      "readers decode the kind as the restore"
      true
      (List.for_all
         (fun kind ->
            Event_kind.Task.of_string kind = Some Event_kind.Task.Restored_from_archive)
         task_kinds))
;;

(* The same GC pass that restores an archive-only non-terminal task must use the
   restored live task set when pruning old messages.  Otherwise the restored
   task survives but its old task-reference message is deleted immediately. *)
let test_gc_restored_task_preserves_old_messages_same_pass () =
  with_test_env (fun config ->
    let orphan =
      gc_make_task
        ~id:"task-904"
        ~created_at:gc_ancient_ts
        ~status:
          (Masc_domain.AwaitingVerification
             { assignee = "claude"
             ; started_at = gc_ancient_ts
             ; submitted_at = gc_ancient_ts
             ; verification_id = "verif-904"
             })
    in
    append_archive config [ orphan ];
    let content = "verification context for task-904" in
    let _ =
      Workspace.broadcast ~audience:Workspace_broadcast.System_record
        config
        ~from_agent:"claude"
        ~content
    in
    let message_path = gc_backdate_message config ~content in
    let _ = Workspace.gc config ~days:1 () in
    Alcotest.(check bool)
      "orphaned obligation restored to live backlog"
      true
      (gc_backlog_has config "task-904");
    Alcotest.(check bool)
      "old message referencing restored task preserved"
      true
      (Sys.file_exists message_path))
;;

(* Regression guard: terminal (Done/Cancelled) tasks past the cutoff are still
   archived, so the fix does not disable GC's intended behaviour. *)
let test_gc_archives_terminal_tasks () =
  with_test_env (fun config ->
    let done_task =
      gc_make_task
        ~id:"task-902"
        ~created_at:gc_ancient_ts
        ~status:
          (Masc_domain.Done
             { assignee = "claude"; completed_at = gc_ancient_ts; notes = None })
    in
    let cancelled_task =
      gc_make_task
        ~id:"task-903"
        ~created_at:gc_ancient_ts
        ~status:
          (Masc_domain.Cancelled
             { cancelled_by = "claude"; cancelled_at = gc_ancient_ts; reason = None })
    in
    write_tasks config [ done_task; cancelled_task ];
    let _ = Workspace.gc config ~days:1 () in
    Alcotest.(check bool)
      "done task removed from live backlog"
      false
      (gc_backlog_has config "task-902");
    Alcotest.(check bool)
      "cancelled task removed from live backlog"
      false
      (gc_backlog_has config "task-903");
    let archive_ids = Workspace.read_archive_task_ids config in
    Alcotest.(check bool) "done task archived" true (List.mem 902 archive_ids);
    Alcotest.(check bool) "cancelled task archived" true (List.mem 903 archive_ids))
;;

let gc_done_task id =
  gc_make_task
    ~id
    ~created_at:gc_ancient_ts
    ~status:
      (Masc_domain.Done
         { assignee = "claude"; completed_at = gc_ancient_ts; notes = None })
;;

(* The backlog commit is the point after which an archived task lives only in
   the archive, so a crash right after it loses whatever the archive does not
   hold yet. [install_committed_observer] runs when the backlog commit settles: read
   the archive there. *)
(* The restored task is in the backlog before the archive copy is dropped. An
   archive that stops being readable in between makes the pass fail, leaves the
   archive as it was, and the next pass drops the copy without holding the task
   twice. *)
let test_gc_stops_when_the_archive_cannot_be_read_to_drop_a_restored_task () =
  with_test_env (fun config ->
    let orphan =
      gc_make_task
        ~id:"task-905"
        ~created_at:gc_ancient_ts
        ~status:
          (Masc_domain.AwaitingVerification
             { assignee = "claude"
             ; started_at = gc_ancient_ts
             ; submitted_at = gc_ancient_ts
             ; verification_id = "verif-905"
             })
    in
    append_archive config [ orphan ];
    let path = Workspace_utils_paths_backend.archive_path config in
    let archive_before = Fs_compat.load_file path in
    let broken = "this is not json" in
    Workspace_backlog.install_committed_observer (fun ~base_path:_ ->
      Fs_compat.save_file path broken);
    Fun.protect
      ~finally:(fun () -> Workspace_backlog.install_committed_observer (fun ~base_path:_ -> ()))
      (fun () ->
        match Workspace.gc config ~days:1 () with
        | (_ : string) -> Alcotest.fail "the pass finished although the archive could not be read"
        | exception Workspace.Task_archive_failed detail ->
          Alcotest.(check bool) "the error names the archive file" true
            (str_contains detail "tasks-archive.json"));
    Alcotest.(check string) "the unreadable archive is left as it was" broken
      (Fs_compat.load_file path);
    Alcotest.(check bool) "the restored task is in the backlog" true
      (gc_backlog_has config "task-905");
    Fs_compat.save_file path archive_before;
    let _ = Workspace.gc config ~days:1 () in
    Alcotest.(check bool) "the next pass drops the archive copy" false
      (List.mem 905 (Workspace.read_archive_task_ids config));
    Alcotest.(check bool) "the task stays in the backlog" true
      (gc_backlog_has config "task-905"))
;;

let test_gc_archives_before_it_commits_the_backlog () =
  with_test_env (fun config ->
    write_tasks config [ gc_done_task "task-920"; gc_done_task "task-921" ];
    let archive_ids_at_commit = ref [] in
    Workspace_backlog.install_committed_observer (fun ~base_path:_ ->
      archive_ids_at_commit :=
        List.sort Int.compare (Workspace.read_archive_task_ids config)
        :: !archive_ids_at_commit);
    Fun.protect
      ~finally:(fun () -> Workspace_backlog.install_committed_observer (fun ~base_path:_ -> ()))
      (fun () -> ignore (Workspace.gc config ~days:1 ()));
    (match !archive_ids_at_commit with
     | [ ids ] ->
       Alcotest.(check (list int))
         "the archive already holds both tasks when the backlog commit settles"
         [ 920; 921 ]
         ids
     | commits ->
       Alcotest.fail
         (Printf.sprintf "expected one backlog commit, saw %d" (List.length commits)));
    Alcotest.(check bool) "first task left the live backlog" false
      (gc_backlog_has config "task-920");
    Alcotest.(check bool) "second task left the live backlog" false
      (gc_backlog_has config "task-921"))
;;

(* A directory where the archive file should be cannot be read as an archive.
   That is not an empty archive: GC stops before it touches the backlog, so
   the task it was about to archive stays live, and the path is left alone. *)
let test_gc_stops_before_the_backlog_when_the_archive_is_unreadable () =
  with_test_env (fun config ->
    write_tasks config [ gc_done_task "task-922" ];
    let archive_path = Workspace_utils_paths_backend.archive_path config in
    Fs_compat.mkdir_p archive_path;
    let occupant = Filename.concat archive_path "occupant" in
    Fs_compat.save_file occupant "keep";
    Fun.protect
      ~finally:(fun () ->
        Sys.remove occupant;
        Unix.rmdir archive_path)
      (fun () ->
        (match Workspace.gc config ~days:1 () with
         | (_ : string) -> Alcotest.fail "gc returned although the archive cannot be read"
         | exception Workspace.Task_archive_failed detail ->
           Alcotest.(check bool)
             "the failure names the archive file"
             true
             (str_contains detail "tasks-archive.json"));
        Alcotest.(check bool) "the task is still live" true
          (gc_backlog_has config "task-922");
        Alcotest.(check bool) "the archive path is untouched" true
          (Sys.file_exists occupant)))
;;

(* ============================================================ *)
(* Task ID Parsing Tests                                         *)
(* ============================================================ *)

let test_task_id_to_int_valid () =
  match Workspace.task_id_to_int "task-001" with
  | Some 1 -> ()
  | _ -> Alcotest.fail "Expected Some 1"
;;

let test_task_id_to_int_large () =
  match Workspace.task_id_to_int "task-999" with
  | Some 999 -> ()
  | _ -> Alcotest.fail "Expected Some 999"
;;

let test_task_id_to_int_invalid_prefix () =
  match Workspace.task_id_to_int "issue-001" with
  | None -> ()
  | Some _ -> Alcotest.fail "Expected None"
;;

let test_task_id_to_int_empty () =
  match Workspace.task_id_to_int "" with
  | None -> ()
  | Some _ -> Alcotest.fail "Expected None"
;;

let test_task_id_to_int_only_prefix () =
  match Workspace.task_id_to_int "task-" with
  | None -> ()
  | Some _ -> Alcotest.fail "Expected None"
;;

let test_next_task_number_includes_durable_event_history () =
  with_test_env (fun config ->
    let events_dir = Filename.concat (Workspace.masc_dir config) "events" in
    let month_dir = Filename.concat events_dir "2026-08" in
    Fs_compat.mkdir_p month_dir;
    let path = Filename.concat month_dir "26.jsonl" in
    let lines =
      [ `Assoc [ "type", `String "task_transition"; "task", `String "task-537" ]
      ; `Assoc
          [ "type", `String "task_completion_verdict"
          ; "task_id", `String "task-538"
          ]
      ]
      |> List.map Yojson.Safe.to_string
      |> String.concat "\n"
    in
    Fs_compat.save_file path (lines ^ "\n");
    Alcotest.(check int)
      "durable history high-water mark"
      539
      (Workspace.next_task_number config (Workspace.read_backlog config));
    let appended =
      lines
      ^ "\n"
      ^ Yojson.Safe.to_string
          (`Assoc [ "type", `String "task_transition"; "task_id", `String "task-612" ])
      ^ "\n"
    in
    Fs_compat.save_file path appended;
    Alcotest.(check int)
      "durable history incremental append updates high-water mark"
      613
      (Workspace.next_task_number config (Workspace.read_backlog config));
    let st_before = Unix.stat path in
    let same_size_rewrite =
      lines
      ^ "\n"
      ^ Yojson.Safe.to_string
          (`Assoc [ "type", `String "task_transition"; "task_id", `String "task-912" ])
      ^ "\n"
    in
    Fs_compat.save_file path same_size_rewrite;
    Unix.utimes path st_before.Unix.st_atime st_before.Unix.st_mtime;
    Alcotest.(check int)
      "durable history same-size newest-file rewrite invalidates cache"
      913
      (Workspace.next_task_number config (Workspace.read_backlog config));
    Unix.unlink path;
    let rotated_999 = Filename.concat month_dir "26.999.jsonl" in
    let rotated_1000 = Filename.concat month_dir "26.1000.jsonl" in
    let stray_file = Filename.concat month_dir "zz.tmp" in
    Fs_compat.save_file
      rotated_999
      (Yojson.Safe.to_string
         (`Assoc [ "type", `String "task_transition"; "task_id", `String "task-700" ])
       ^ "\n");
    Fs_compat.save_file
      rotated_1000
      (Yojson.Safe.to_string
         (`Assoc [ "type", `String "task_transition"; "task_id", `String "task-750" ])
       ^ "\n");
    Fs_compat.save_file stray_file "not-a-day-file\n";
    Alcotest.(check int)
      "durable history rotated 4-digit sequence warm baseline"
      751
      (Workspace.next_task_number config (Workspace.read_backlog config));
    let st_rot = Unix.stat rotated_1000 in
    Fs_compat.save_file
      rotated_1000
      (Yojson.Safe.to_string
         (`Assoc [ "type", `String "task_transition"; "task_id", `String "task-850" ])
       ^ "\n");
    Unix.utimes rotated_1000 st_rot.Unix.st_atime st_rot.Unix.st_mtime;
    Alcotest.(check int)
      "same-size rewrite on 26.1000.jsonl invalidates cache ahead of 26.999.jsonl and zz.tmp"
      851
      (Workspace.next_task_number config (Workspace.read_backlog config)))
;;

let test_next_task_number_rejects_unreadable_or_broken_event_history () =
  with_test_env (fun config ->
    let seed_backlog : Masc_domain.backlog =
      { tasks =
          [ { id = "task-100"
            ; title = "Restored high-water baseline"
            ; description = "backlog only reaches 100"
            ; task_status = Masc_domain.Todo
            ; priority = 1
            ; files = []
            ; created_at = "2026-08-26T00:00:00Z"
            ; created_by = None
            ; predecessor_task_id = None
            ; contract = None
            ; handoff_context = None
            ; cycle_count = 0
            ; flaw_rejections = []
            ; execution_links = Masc_domain.no_execution_links
            }
          ]
      ; last_updated = "2026-08-26T00:00:00Z"
      ; version = 1
      ; task_deletion_receipts = []
      ; patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs; task_creation_receipts = []
      ; pending_completion_rejections = []
      ; delivered_completion_rejections = []
      ; pending_completion_approvals = []
      }
    in
    Workspace.write_backlog config seed_backlog;
    let events_dir = Filename.concat (Workspace.masc_dir config) "events" in
    let month_dir = Filename.concat events_dir "2026-08" in
    Fs_compat.mkdir_p month_dir;
    let path = Filename.concat month_dir "26.jsonl" in
    let event_line =
      Yojson.Safe.to_string
        (`Assoc [ "type", `String "task_transition"; "task_id", `String "task-101" ])
      ^ "\n"
    in
    Fs_compat.save_file path event_line;
    (* Warm the per-file cache first so we also test that cached entries still
       reject subsequent permission failures. *)
    Alcotest.(check int)
      "warm cache observes task-101 in event history"
      102
      (Workspace.next_task_number config (Workspace.read_backlog config));
    Unix.chmod path 0o000;
    Fun.protect
      ~finally:(fun () ->
        (try Unix.chmod path 0o644 with Unix.Unix_error _ -> ()))
      (fun () ->
        let raised_on_unreadable =
          try
            ignore (Workspace.next_task_number config (Workspace.read_backlog config));
            false
          with
          | Unix.Unix_error _ | Sys_error _ -> true
        in
        Alcotest.(check bool)
          "unreadable event file propagates error instead of returning 0"
          true
          raised_on_unreadable;
        (match
           Workspace.add_task_with_result
             config
             ~title:"Must not reuse task-101"
             ~priority:1
             ~description:"unreadable event history must abort task creation"
         with
         | Ok created ->
           Alcotest.failf
             "Expected task creation to fail on unreadable event file, got %s"
             created.task_id
         | Error _ -> ());
        Alcotest.(check int)
          "backlog unchanged after rejected task creation"
          1
          (List.length (Workspace.read_backlog config).tasks));
    let broken_link = Filename.concat month_dir "27.jsonl" in
    Unix.symlink (Filename.concat month_dir "missing-target.jsonl") broken_link;
    Fun.protect
      ~finally:(fun () ->
        (try Unix.unlink broken_link with Unix.Unix_error _ -> ()))
      (fun () ->
        let raised_on_stat_failure =
          try
            ignore (Workspace.next_task_number config (Workspace.read_backlog config));
            false
          with
          | Unix.Unix_error _ | Sys_error _ -> true
        in
        Alcotest.(check bool)
          "stat failure on event file propagates error instead of returning 0"
          true
          raised_on_stat_failure;
        (match
           Workspace.add_task_with_result
             config
             ~title:"Must not ignore broken event stat"
             ~priority:1
             ~description:"stat failure in event history must abort task creation"
         with
         | Ok created ->
           Alcotest.failf
             "Expected task creation to fail on event stat error, got %s"
             created.task_id
         | Error _ -> ()));
    Alcotest.(check int)
      "after restoring readability and removing broken entry, high-water mark is 102"
      102
      (Workspace.next_task_number config (Workspace.read_backlog config));
    Fs_compat.remove_tree events_dir;
    Fs_compat.save_file events_dir "corrupted non-directory events root\n";
    Fun.protect
      ~finally:(fun () ->
        (try Unix.unlink events_dir with Unix.Unix_error _ -> ()))
      (fun () ->
        let raised_on_non_dir_root =
          try
            ignore (Workspace.next_task_number config (Workspace.read_backlog config));
            false
          with
          | Unix.Unix_error _ | Sys_error _ -> true
        in
        Alcotest.(check bool)
          "non-directory .masc/events root propagates error instead of returning 0"
          true
          raised_on_non_dir_root;
        (match
           Workspace.add_task_with_result
             config
             ~title:"Must not allocate ID when .masc/events is a regular file"
             ~priority:1
             ~description:"non-directory .masc/events must abort task creation"
         with
         | Ok created ->
           Alcotest.failf
             "Expected task creation to fail when .masc/events is a regular file, got %s"
             created.task_id
         | Error _ -> ());
        Alcotest.(check int)
          "backlog unchanged when .masc/events is a regular file"
          1
          (List.length (Workspace.read_backlog config).tasks)))
;;

(* ============================================================ *)
(* Archive Task Tests                                            *)
(* ============================================================ *)

let test_append_archive_tasks () =
  with_test_env (fun config ->
    let task : Masc_domain.task =
      { id = "task-test"
      ; title = "Archive Test"
      ; description = "Test description"
      ; task_status =
          Masc_domain.Done
            { assignee = "claude"; completed_at = "2026-01-01T00:00:00Z"; notes = None }
      ; priority = 1
      ; files = []
      ; created_at = "2026-01-01T00:00:00Z"
      ; created_by = None
      ; predecessor_task_id = None
      ; contract = None
      ; handoff_context = None
      ; cycle_count = 0
      ; flaw_rejections = []
      ; execution_links = Masc_domain.no_execution_links
      }
    in
    append_archive config [ task ];
    (* Add a new task to verify archive max ID is checked *)
    let result = Workspace.add_task config ~title:"New Task" ~priority:1 ~description:"" in
    Alcotest.(check bool) "task added" true (contains_check result))
;;

let archive_file config = Workspace_utils_paths_backend.archive_path config

let archive_append_error config tasks =
  match Workspace.append_archive_tasks config tasks with
  | Ok () -> Alcotest.fail "append reported success on an archive it cannot read"
  | Error detail -> detail
;;

(* A file that is not an archive stays exactly as it was: the append reports
   the failure and does not replace it with a new archive of one task. *)
let test_append_archive_tasks_refuses_a_file_that_is_not_an_archive () =
  List.iter
    (fun (label, content) ->
      with_test_env (fun config ->
        let path = archive_file config in
        Fs_compat.save_file path content;
        let detail = archive_append_error config [ gc_done_task "task-930" ] in
        Alcotest.(check bool)
          (label ^ ": the error names the archive file")
          true
          (str_contains detail "tasks-archive.json");
        Alcotest.(check string)
          (label ^ ": the file is untouched")
          content
          (Fs_compat.load_file path)))
    [ "not json", "this is not json"
    ; "blank", ""
    ; "no tasks list", {|{"last_updated":"2026-01-01T00:00:00Z"}|}
    ; "tasks is not a list", {|{"tasks":"task-1"}|}
    ]
;;

(* The same files stay as they were when rows are dropped: rewriting the
   archive from what could not be read would erase every row it holds. *)
let test_drop_archive_tasks_refuses_a_file_that_is_not_an_archive () =
  List.iter
    (fun (label, content) ->
      with_test_env (fun config ->
        let path = archive_file config in
        Fs_compat.save_file path content;
        (match Workspace_task_id.drop_archive_tasks config ~ids:[ "task-930" ] with
         | Ok () -> Alcotest.fail (label ^ ": the drop reported success on an archive it cannot read")
         | Error detail ->
           Alcotest.(check bool)
             (label ^ ": the error names the archive file")
             true
             (str_contains detail "tasks-archive.json"));
        Alcotest.(check string)
          (label ^ ": the file is untouched")
          content
          (Fs_compat.load_file path)))
    [ "not json", "this is not json"
    ; "blank", ""
    ; "no tasks list", {|{"last_updated":"2026-01-01T00:00:00Z"}|}
    ; "tasks is not a list", {|{"tasks":"task-1"}|}
    ]
;;

let archive_rows config =
  match Yojson.Safe.from_string (Fs_compat.load_file (archive_file config)) with
  | `Assoc fields ->
    (match List.assoc_opt "tasks" fields with
     | Some (`List rows) -> rows
     | Some _ | None -> Alcotest.fail "the archive lost its tasks list")
  | _ -> Alcotest.fail "the archive is not an object"
;;

(* The single archive row with [id], decoded as the Task it has to be. *)
let archived_task config id =
  match
    List.filter (fun row -> Json_util.get_string row "id" = Some id) (archive_rows config)
  with
  | [ row ] ->
    (match Masc_domain.task_of_yojson row with
     | Ok task -> task
     | Error detail ->
       Alcotest.fail (id ^ " is in the archive but does not decode: " ^ detail))
  | rows ->
    Alcotest.fail
      (Printf.sprintf "%s: expected one archive row, found %d" id (List.length rows))
;;

let test_gc_moves_only_unambiguous_rows () =
  with_test_env (fun config ->
    let todo id = gc_make_task ~id ~created_at:gc_ancient_ts ~status:Masc_domain.Todo in
    let row = Masc_domain.task_to_yojson in
    let done_a = gc_done_task "task-950" in
    let done_b = { done_a with title = "other result" } in
    let shared = gc_done_task "task-951" in
    let blocked = gc_done_task "task-952" in
    let move = gc_done_task "task-953" in
    let restore = todo "task-954" in
    let live = [done_a; shared; done_b; todo shared.id; blocked] in
    let archived = [
      row (todo done_a.id);
      row (todo blocked.id); row blocked;
      row (todo "task-955"); row (todo "task-955");
      row (todo "task-956"); `Assoc ["id", `String " task-956 "];
      row (todo "task-957"); `Assoc ["id", `String "task-957"]
    ] in
    write_tasks config (move :: live);
    Workspace.write_json config (archive_file config)
      (`Assoc ["tasks", `List (row restore :: archived)]);
    let content = "task-955 still needs resolution" in
    ignore (Workspace.broadcast ~audience:Workspace_broadcast.System_record
              config ~from_agent:"claude" ~content);
    let message = gc_backdate_message config ~content in
    ignore (Workspace.gc config ~days:1 ());
    let after = Workspace.read_backlog config in
    Alcotest.(check bool) "only the unambiguous rows moved" true
      (after.tasks = live @ [restore]);
    Alcotest.(check bool) "the archive retained the disputed rows" true
      (archive_rows config = archived @ [row move]);
    Alcotest.(check bool) "message for disputed obligation retained" true
      (Sys.file_exists message);
    let bytes = Fs_compat.load_file (archive_file config) in
    ignore (Workspace.archive_terminal_tasks config ~days:1 ());
    Alcotest.(check bool) "retry leaves disputed backlog alone" true
      (after = Workspace.read_backlog config);
    Alcotest.(check string) "retry leaves disputed archive alone" bytes
      (Fs_compat.load_file (archive_file config)))
;;

let test_gc_retains_every_disputed_message () =
  with_test_env (fun config ->
    let raw = {|{"tasks":[{"id":"task-960","id":"task-961","status":"todo"},{"id":null,"id":"task-962","status":"todo"}]}|} in
    Fs_compat.save_file (archive_file config) raw;
    let old_message id =
      let content = "evidence for " ^ id in
      ignore (Workspace.broadcast ~audience:Workspace_broadcast.System_record
                config ~from_agent:"claude" ~content);
      gc_backdate_message config ~content
    in
    let messages = List.map old_message ["task-960"; "task-961"; "task-962"] in
    let unrelated = old_message "task-963" in
    ignore (Workspace.gc config ~days:1 ());
    Alcotest.(check bool) "messages for all disputed identities" true
      (List.for_all Sys.file_exists messages);
    Alcotest.(check bool) "other messages expired" false (Sys.file_exists unrelated);
    Alcotest.(check string) "original archive" raw (Fs_compat.load_file (archive_file config)))
;;

let test_gc_cannot_restore_invalid_or_deleted_work () =
  with_test_env (fun config ->
    let deleted_task_id = match Masc_domain.task_deletion_task_id_of_string "task-970" with
      | Ok id -> id
      | Error detail -> Alcotest.fail detail in
    let tombstone : Masc_domain.task_deletion_receipt =
      { deletion_id = "delete-970"; deleted_task_id; requested_at = gc_ancient_ts
      ; phase = Cleanup_verified } in
    let backlog = Workspace.read_backlog config in
    Workspace.write_backlog config { backlog with task_deletion_receipts = [tombstone] };
    let snapshot = Workspace.read_backlog config in
    let raw = {|{"tasks":[{"id":"bad/id","status":"todo"},{"id":"task-970","status":"todo"}]}|} in
    Fs_compat.save_file (archive_file config) raw;
    ignore (Workspace.archive_terminal_tasks config ~days:1 ());
    Alcotest.(check bool) "no resurrection or invalid scheduler candidate" true
      (Workspace.read_backlog config = snapshot);
    Alcotest.(check string) "copies preserved for repair" raw (Fs_compat.load_file (archive_file config)))
;;

let test_gc_rechecks_rows_before_dropping_a_restored_task () =
  with_test_env (fun config ->
    let id = "task-958" in
    let orphan = gc_make_task ~id ~created_at:gc_ancient_ts ~status:Masc_domain.Todo in
    append_archive config [orphan];
    let disputed = List.map Masc_domain.task_to_yojson [orphan; gc_done_task id] in
    Workspace_backlog.install_committed_observer (fun ~base_path:_ ->
      Workspace.write_json config (archive_file config) (`Assoc ["tasks", `List disputed]));
    Fun.protect
      ~finally:(fun () -> Workspace_backlog.install_committed_observer (fun ~base_path:_ -> ()))
      (fun () ->
        match Workspace.archive_terminal_tasks config ~days:1 () with
        | _ -> Alcotest.fail "a late duplicate must stop the drop"
        | exception Workspace.Task_archive_failed _ -> ());
    let live = Workspace.read_backlog config in
    Alcotest.(check bool) "restore already committed" true (live.tasks = [orphan]);
    ignore (Workspace.archive_terminal_tasks config ~days:1 ());
    Alcotest.(check bool) "no second restore" true (live = Workspace.read_backlog config);
    Alcotest.(check bool) "both disputed copies survive" true (archive_rows config = disputed))
;;

let test_archive_writers_refuse_ambiguous_targets () =
  with_test_env (fun config ->
    let path = archive_file config in
    let raw = {|{"tasks":[{"id":"task-960"},{"id":"task-960"},{"id":"task-961","id":"task-962"}]}|} in
    Fs_compat.save_file path raw;
    let duplicate = gc_done_task "task-963" in
    Alcotest.(check bool) "duplicate input refused" true
      (Result.is_error (Workspace.append_archive_tasks config [duplicate; duplicate]));
    List.iter (fun id ->
      Alcotest.(check bool) "ambiguous replacement refused" true
        (Result.is_error (Workspace.append_archive_tasks config [gc_done_task id]));
      Alcotest.(check bool) "ambiguous drop refused" true
        (Result.is_error (Workspace_task_id.drop_archive_tasks config ~ids:[id])))
      ["task-960"; "task-961"; "task-962"];
    Alcotest.(check string) "no archive write" raw (Fs_compat.load_file path))
;;

let test_archive_lookup_refuses_hidden_alias () =
  with_test_env (fun config ->
    let task_id = "task-973" in
    let row = Masc_domain.task_to_yojson (gc_done_task task_id) in
    let path = archive_file config in
    let lookup rows =
      Fs_compat.save_file path (Yojson.Safe.to_string (`Assoc ["tasks", `List rows]));
      Workspace_task_id.read_archived_task_r config ~task_id
    in
    (match lookup [row] with
     | Ok (Some _) -> ()
     | _ -> Alcotest.fail "missing the original archived task");
    List.iter (fun alias ->
      Alcotest.(check bool) "ambiguous archive" true (Result.is_error (lookup [row; alias])))
      [ `Assoc ["id", `String " task-973 "]
      ; `Assoc ["id", `String "another"; "id", `String task_id] ])
;;

let allocation_pool_jobs () =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
    String.ends_with ~suffix:"Workspace_task_id.allocate_reserved"
      (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0
;;

(* The history a number is checked against is read on a worker, and an
   unreadable history still comes back as the [Error] it is without one. *)
let test_task_number_is_allocated_on_the_pool () =
  with_test_env ~pooled:true (fun config ->
    let month_dir =
      Filename.concat (Filename.concat (Workspace.masc_dir config) "events") "2026-08" in
    Fs_compat.mkdir_p month_dir;
    let path = Filename.concat month_dir "26.jsonl" in
    let record id =
      Fs_compat.save_file path
        (Yojson.Safe.to_string (`Assoc [ "type", `String "task_transition"; "task", `String id ])
         ^ "\n") in
    let next () =
      Workspace_task_id.next_task_number_r config (Workspace.read_backlog config) ~count:1 in
    let before = allocation_pool_jobs () in
    record "task-537";
    Alcotest.(check (result int string)) "after the newest event" (Ok 538) (next ());
    Alcotest.(check int) "one pool job" 1 (allocation_pool_jobs () - before);
    record (Printf.sprintf "task-%d0" max_int);
    Alcotest.(check bool) "a number past the range is an error" true
      (Result.is_error (next ())))
;;

let test_task_number_reserves_aliases_and_entire_batch () =
  with_test_env (fun config ->
    let next count =
      Workspace_task_id.next_task_number_r config (Workspace.read_backlog config) ~count in
    let expect n = function
      | Ok actual -> Alcotest.(check int) "next number" n actual
      | Error detail -> Alcotest.fail detail in
    write_tasks config [gc_done_task " task-970 "];
    expect 971 (next 1);
    let path = archive_file config in
    Fs_compat.save_file path {|{"tasks":[{"id":" task-972 "}]}|};
    expect 973 (next 2);
    let numbered n = gc_done_task (Printf.sprintf "task-%d" n) in
    write_tasks config [numbered (max_int - 1)];
    expect max_int (next 1);
    Alcotest.(check bool) "second number would wrap" true (Result.is_error (next 2));
    write_tasks config [numbered max_int];
    Alcotest.(check bool) "single number would wrap" true (Result.is_error (next 1));
    write_tasks config [gc_done_task (Printf.sprintf "task-%d0" max_int)];
    Alcotest.(check bool) "oversize number cannot vanish" true (Result.is_error (next 1));
    write_tasks config [];
    List.iter (fun raw ->
      Fs_compat.save_file path raw;
      Alcotest.(check bool) "unknown archive maximum" true (Result.is_error (next 1));
      Alcotest.(check string) "no replacement of damaged archive" raw (Fs_compat.load_file path))
      [ "broken"; ""; {|{"tasks":null}|}; {|{"tasks":[],"tasks":[{"id":"task-970"}]}|}
      ; {|{"tasks":[{"id":"task-001","id":"task-972"}]}|}; {|{"tasks":[{}]}|}
      ; {|{"tasks":[{"id":42}]}|} ])
;;

(* Only the tasks given replace anything. A row with no id is not a duplicate
   of anything, and two rows that share an id are not ours to merge: the rule
   [drop_archive_tasks] already applies to the same file. *)
let test_append_archive_tasks_keeps_the_rows_it_does_not_replace () =
  with_test_env (fun config ->
    Fs_compat.save_file
      (archive_file config)
      {|{"tasks":[{"title":"row with no id"},{"id":"task-943","title":"first copy"},{"id":"task-943","title":"second copy"}]}|};
    append_archive config [ gc_done_task "task-931" ];
    let rows = archive_rows config in
    Alcotest.(check int) "the three rows and the new one" 4 (List.length rows);
    let titles = List.filter_map (fun row -> Json_util.get_string row "title") rows in
    List.iter
      (fun title -> Alcotest.(check bool) (title ^ " survived") true (List.mem title titles))
      [ "row with no id"; "first copy"; "second copy"; "GC task-931" ])
;;

(* The tasks given are the current copies. An archive row with the same id that
   does not decode as a Task must not stand in for one. *)
let test_append_archive_tasks_replaces_a_row_that_does_not_decode () =
  with_test_env (fun config ->
    Fs_compat.save_file
      (archive_file config)
      {|{"tasks":[{"id":"task-942","title":"incomplete"}]}|};
    append_archive config [ gc_done_task "task-942" ];
    let archived = archived_task config "task-942" in
    Alcotest.(check bool) "the row is the Done task given" true
      (Masc_domain.task_status_is_terminal archived.task_status))
;;

(* The backlog commit must not leave a Task nowhere readable: an archive row
   with the same id that does not decode is replaced by the row GC archives. *)
let test_gc_archives_over_a_same_id_row_that_does_not_decode () =
  with_test_env (fun config ->
    write_tasks config [ gc_done_task "task-940" ];
    Fs_compat.save_file
      (archive_file config)
      {|{"tasks":[{"id":"task-940","title":"incomplete"}]}|};
    let _ = Workspace.gc config ~days:1 () in
    Alcotest.(check bool) "the task left the live backlog" false
      (gc_backlog_has config "task-940");
    let archived = archived_task config "task-940" in
    Alcotest.(check bool) "the archive holds the finished task" true
      (Masc_domain.task_status_is_terminal archived.task_status))
;;

(* A stale non-terminal copy sits in the archive while the backlog holds the
   same task finished. The backlog's row is the current one: GC archives it
   over the stale copy, does not bring the stale copy back into the backlog,
   and does not drop the row it has just written. *)
let test_gc_archives_a_finished_task_over_its_stale_orphan_copy () =
  with_test_env (fun config ->
    let stale =
      gc_make_task
        ~id:"task-941"
        ~created_at:gc_ancient_ts
        ~status:
          (Masc_domain.AwaitingVerification
             { assignee = "claude"
             ; started_at = gc_ancient_ts
             ; submitted_at = gc_ancient_ts
             ; verification_id = "verif-941"
             })
    in
    append_archive config [ stale ];
    write_tasks config [ gc_done_task "task-941" ];
    let _ = Workspace.gc config ~days:1 () in
    Alcotest.(check bool) "the stale copy is not brought back" false
      (gc_backlog_has config "task-941");
    let archived = archived_task config "task-941" in
    Alcotest.(check bool) "the archive holds the finished task" true
      (Masc_domain.task_status_is_terminal archived.task_status);
    Alcotest.(check int) "no orphan is left in the archive" 0
      (List.length (Workspace.read_orphaned_nonterminal_tasks config)))
;;

(* The Memory backend uses the same per-path cooperative backlog/archive
   locks, without filesystem lease retries. Wait for the actual queued lock
   claimant rather than choosing a sleep duration for the interleaving. *)
let gc_wait_for_lock_waiter path =
  let rec wait () =
    if File_lock_eio.For_testing.holders_and_waiters ~lock_path:path < 2 then begin
      Eio.Fiber.yield ();
      wait ()
    end
  in
  wait ()
;;

let with_gc_memory_env f =
  Eio_main.run (fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let root = Filename.temp_dir "masc-gc-serialization-" "" in
    let original = Workspace.default_config root in
    let config =
      { original with
        backend = Workspace_utils.Memory (Backend.Memory.create ()) }
    in
    ignore (Workspace.init config ~agent_name:None);
    Fun.protect
      ~finally:(fun () ->
        ignore (Workspace.reset config);
        Unix.rmdir root)
      (fun () -> f config))
;;

(* A GC queued behind a competing pass must read the orphan snapshot after
   acquiring the backlog lock. The competing pass replaces the stale orphan
   with its terminal row and removes it from the backlog while holding that
   lock. A pre-lock snapshot would resurrect the stale row and drop the
   terminal archive record. *)
let test_gc_queued_pass_preserves_new_terminal_archive () =
  with_gc_memory_env (fun config ->
    let stale = gc_make_task ~id:"task-942" ~created_at:gc_ancient_ts
        ~status:Masc_domain.Todo in
    append_archive config [ stale ];
    write_tasks config [ gc_done_task "task-942" ];
    let lock_path = Workspace_backlog.backlog_lock_path config in
    Eio.Switch.run (fun sw ->
      Workspace_utils.with_file_lock config lock_path (fun () ->
        Eio.Fiber.fork ~sw (fun () -> ignore (Workspace.gc config ~days:1 ()));
        gc_wait_for_lock_waiter lock_path;
        append_archive config [ gc_done_task "task-942" ];
        write_tasks config []));
    Alcotest.(check bool) "queued GC does not resurrect the stale obligation"
      false (gc_backlog_has config "task-942");
    let archived = archived_task config "task-942" in
    Alcotest.(check bool) "queued GC preserves the terminal archive row"
      true (Masc_domain.task_status_is_terminal archived.task_status))
;;

(* Block restore cleanup at the archive lock. The backlog commit has settled,
   but the GC must retain its backlog lock until the stale archive copy is
   gone; otherwise another pass can archive a newer row before cleanup. *)
let test_gc_restore_holds_backlog_lock_through_archive_cleanup () =
  with_gc_memory_env (fun config ->
    let orphan = gc_make_task ~id:"task-943" ~created_at:gc_ancient_ts
        ~status:Masc_domain.Todo in
    append_archive config [ orphan ];
    let archive_path = Workspace_utils_paths_backend.archive_path config in
    let backlog_path = Workspace_backlog.backlog_lock_path config in
    let committed, resolve_committed = Eio.Promise.create () in
    Workspace_backlog.install_committed_observer (fun ~base_path:_ ->
      Eio.Promise.resolve resolve_committed ());
    Fun.protect
      ~finally:(fun () -> Workspace_backlog.install_committed_observer (fun ~base_path:_ -> ()))
      (fun () ->
        Eio.Switch.run (fun sw ->
          Workspace_utils.with_file_lock config archive_path (fun () ->
            Eio.Fiber.fork ~sw (fun () -> ignore (Workspace.gc config ~days:1 ()));
            Eio.Promise.await committed;
            gc_wait_for_lock_waiter archive_path;
            Alcotest.(check int) "GC retains backlog lock while cleanup waits"
              1 (File_lock_eio.For_testing.holders_and_waiters ~lock_path:backlog_path))));
    Alcotest.(check bool) "restored obligation stays live" true
      (gc_backlog_has config "task-943");
    Alcotest.(check bool) "cleanup removes the stale archive copy" false
      (List.mem 943 (Workspace.read_archive_task_ids config)))
;;

(* A missing archive is an empty one: the first append creates it. *)
let test_append_archive_tasks_creates_the_archive () =
  with_test_env (fun config ->
    Alcotest.(check bool) "precondition: no archive yet" false
      (Sys.file_exists (archive_file config));
    append_archive config [ gc_done_task "task-932" ];
    Alcotest.(check (list int)) "the archive holds the task" [ 932 ]
      (Workspace.read_archive_task_ids config))
;;

(* ============================================================ *)
(* predecessor_task_id (linked re-run tasks)                     *)
(* ============================================================ *)

let predecessor_of config task_id =
  match
    List.find_opt
      (fun (t : Masc_domain.task) -> String.equal t.id task_id)
      (Workspace.read_backlog config).tasks
  with
  | Some t -> t.predecessor_task_id
  | None -> Alcotest.fail (Printf.sprintf "%s missing from backlog" task_id)
;;

let test_predecessor_unknown_rejected () =
  with_test_env (fun config ->
    match
      Workspace.add_task_with_result
        config
        ~title:"Re-run"
        ~priority:2
        ~description:""
        ~predecessor_task_id:"task-999"
    with
    | Error (Workspace.Unknown_predecessor "task-999") -> ()
    | Error e ->
      Alcotest.fail
        ("unexpected error: " ^ Workspace.add_task_error_to_string e)
    | Ok _ -> Alcotest.fail "unknown predecessor accepted")
;;

let test_predecessor_non_terminal_rejected () =
  with_test_env (fun config ->
    let _ =
      Workspace.add_task config ~title:"Original" ~priority:2 ~description:""
    in
    match
      Workspace.add_task_with_result
        config
        ~title:"Re-run of original"
        ~priority:2
        ~description:""
        ~predecessor_task_id:"task-001"
    with
    | Error
        (Workspace.Predecessor_not_terminal
           { predecessor_task_id = "task-001"; status = Masc_domain.Task_status_tag.Todo }) -> ()
    | Error e ->
      Alcotest.fail
        ("unexpected error: " ^ Workspace.add_task_error_to_string e)
    | Ok _ -> Alcotest.fail "non-terminal predecessor accepted")
;;

let test_predecessor_terminal_accepted_and_persisted () =
  with_test_env (fun config ->
    let claude = find_agent_name_by_prefix config "claude" in
    let _ =
      Workspace.add_task config ~title:"Original" ~priority:2 ~description:""
    in
    (* Todo -> Done is not a legal transition even under System authority;
       walk the task to InProgress first (this test was added by #23668
       during a compile-red main, so the invalid setup never ran). *)
    let _ = Workspace.claim_task_r config ~agent_name:claude ~task_id:"task-001" () in
    (match
       Workspace.transition_task_r
         config
         ~agent_name:claude
         ~task_id:"task-001"
         ~action:Masc_domain.Start
         ()
     with
     | Ok _ -> ()
     | Error e ->
       Alcotest.fail ("start failed: " ^ Masc_domain.masc_error_to_string e));
    let completed =
      transition_done_r config ~agent_name:claude ~task_id:"task-001" ~notes:"done"
    in
    Alcotest.(check bool)
      "predecessor completed"
      true
      (match completed with Ok _ -> true | Error _ -> false);
    match
      Workspace.add_task_with_result
        config
        ~title:"Re-run of original"
        ~priority:2
        ~description:""
        ~predecessor_task_id:"task-001"
    with
    | Ok created ->
      (* read_backlog re-decodes from disk: persistence + codec round-trip *)
      Alcotest.(check (option string))
        "predecessor persisted"
        (Some "task-001")
        (predecessor_of config created.task_id)
    | Error e ->
      Alcotest.fail
        ("terminal predecessor rejected: " ^ Workspace.add_task_error_to_string e))
;;

let test_predecessor_blank_treated_as_none () =
  with_test_env (fun config ->
    match
      Workspace.add_task_with_result
        config
        ~title:"No link"
        ~priority:2
        ~description:""
        ~predecessor_task_id:"  "
    with
    | Ok created ->
      Alcotest.(check (option string))
        "blank predecessor is None"
        None
        (predecessor_of config created.task_id)
    | Error e ->
      Alcotest.fail
        ("blank predecessor rejected: " ^ Workspace.add_task_error_to_string e))
;;

(* ============================================================ *)
(* Contract vs. execution links — one concept, one field         *)
(* ============================================================ *)

let task_of config task_id =
  match
    List.find_opt
      (fun (t : Masc_domain.task) -> String.equal t.id task_id)
      (Workspace.read_backlog config).tasks
  with
  | Some t -> t
  | None -> Alcotest.fail (Printf.sprintf "%s missing from backlog" task_id)
;;

let test_task_without_contract_keeps_none () =
  with_test_env (fun config ->
    match
      Workspace.add_task_with_result
        config
        ~title:"Unstated criteria"
        ~priority:2
        ~description:"body text a title-derived criterion would have swallowed"
    with
    | Error e -> Alcotest.fail ("add_task rejected: " ^ Workspace.add_task_error_to_string e)
    | Ok created ->
      let task = task_of config created.task_id in
      Alcotest.(check bool)
        "creation states no criteria rather than inventing them"
        true
        (task.contract = None))
;;

let test_link_execution_artifacts_leaves_contract_alone () =
  with_test_env (fun config ->
    let stated : Masc_domain.task_contract =
      { completion_contract = [ "dashboard renders the linked run" ]
      ; required_evidence = [ "artifact:run.log" ]
      ; inspect_gate_evidence = []
      ; verify_gate_evidence = [ "artifact:run.log" ]
      }
    in
    match
      Workspace.add_task_with_result
        config
        ~contract:stated
        ~title:"Stated criteria"
        ~priority:2
        ~description:""
    with
    | Error e -> Alcotest.fail ("add_task rejected: " ^ Workspace.add_task_error_to_string e)
    | Ok created ->
      (match
         Workspace.link_task_execution_artifacts_r
           config
           ~task_id:created.task_id
           ~session_id:"session-alpha"
           ~operation_id:"op-beta"
           ()
       with
       | Error err ->
         Alcotest.failf "link failed: %s" (Masc_domain.show_masc_error err)
       | Ok _ -> ());
      let task = task_of config created.task_id in
      Alcotest.(check (option string))
        "session id lands on the task"
        (Some "session-alpha")
        task.execution_links.session_id;
      Alcotest.(check (option string))
        "operation id lands on the task"
        (Some "op-beta")
        task.execution_links.operation_id;
      Alcotest.(check (list string))
        "linking did not rewrite the stated criteria"
        stated.completion_contract
        (match task.contract with
         | Some c -> c.completion_contract
         | None -> Alcotest.fail "linking dropped the stated contract"))
;;

let test_link_execution_artifacts_does_not_create_a_contract () =
  with_test_env (fun config ->
    match
      Workspace.add_task_with_result
        config
        ~title:"Unstated criteria, later linked"
        ~priority:2
        ~description:""
    with
    | Error e -> Alcotest.fail ("add_task rejected: " ^ Workspace.add_task_error_to_string e)
    | Ok created ->
      (match
         Workspace.link_task_execution_artifacts_r
           config
           ~task_id:created.task_id
           ~session_id:"session-gamma"
           ()
       with
       | Error err ->
         Alcotest.failf "link failed: %s" (Masc_domain.show_masc_error err)
       | Ok _ -> ());
      let task = task_of config created.task_id in
      Alcotest.(check (option string))
        "session id lands on the task"
        (Some "session-gamma")
        task.execution_links.session_id;
      Alcotest.(check bool)
        "recording who ran it does not state what done means"
        true
        (task.contract = None))
;;

let test_keeper_task_links_follow_admitted_execution () =
  with_test_env (fun config ->
    let task_id =
      match Workspace.add_task_with_result config ~title:"Task execution owner"
              ~priority:2 ~description:"" with
      | Ok created -> created.task_id
      | Error err -> Alcotest.fail (Workspace.add_task_error_to_string err)
    in
    let trace = "trace-reused-across-operations" in
    let record scope =
      Keeper_agent_run_phase5_task_link.run ~config ~keeper_name:"producer"
        ~trace_id:(Result.get_ok (Keeper_id.Trace_id.of_string trace))
        ~task_id:(Some (Result.get_ok (Keeper_id.Task_id.of_string task_id)))
        ~execution_scope:scope
    in
    let direct id =
      Keeper_execution_scope_id.direct_operation (Result.get_ok (Keeper_operation_id.of_string id))
    in
    let check label expected =
      let links = (task_of config task_id).execution_links in
      Alcotest.(check (option string)) "session trace" (Some trace) links.session_id;
      Alcotest.(check (option string)) label expected links.operation_id
    in
    record None;
    check "unscoped turn links only its session" None;
    record (Some (Keeper_execution_scope_id.autonomous_admission Uuidm.nil));
    check "autonomous admission is not a direct request" None;
    record (Some (direct "batch-owner"));
    check "batch carries its admitted execution owner" (Some "batch-owner");
    record (Some (direct "next-operation"));
    check "a later request on the same trace is distinguishable" (Some "next-operation");
    record None;
    check "session-only work preserves the last observed direct owner" (Some "next-operation");
    record (Some (direct "batch-owner"));
    check "resuming an earlier operation records it again" (Some "batch-owner"))
;;

let test_execution_links_codec_omits_empty () =
  let task = gc_make_task ~id:"task-l1" ~created_at:gc_ancient_ts ~status:Masc_domain.Todo in
  let keys =
    match Masc_domain.task_to_yojson task with
    | `Assoc kvs -> List.map fst kvs
    | _ -> []
  in
  Alcotest.(check bool)
    "unlinked task writes no execution_links key"
    false
    (List.mem "execution_links" keys);
  (match Masc_domain.task_of_yojson (Masc_domain.task_to_yojson task) with
   | Ok decoded ->
     Alcotest.(check bool)
       "absent key decodes to no links"
       true
       (decoded.execution_links = Masc_domain.no_execution_links)
   | Error e -> Alcotest.fail ("decode without key failed: " ^ e));
  let linked =
    { task with
      execution_links = { operation_id = Some "op-1"; session_id = Some "sess-1" }
    }
  in
  match Masc_domain.task_of_yojson (Masc_domain.task_to_yojson linked) with
  | Ok decoded ->
    Alcotest.(check (option string))
      "operation id round-trips"
      (Some "op-1")
      decoded.execution_links.operation_id;
    Alcotest.(check (option string))
      "session id round-trips"
      (Some "sess-1")
      decoded.execution_links.session_id
  | Error e -> Alcotest.fail ("decode with key failed: " ^ e)
;;

let set_json_member key value = function
  | `Assoc fields -> `Assoc ((key, value) :: List.remove_assoc key fields)
  | other -> other

;;

let test_task_codec_rejects_malformed_execution_links () =
  let task =
    gc_make_task ~id:"task-l3" ~created_at:gc_ancient_ts ~status:Masc_domain.Todo
  in
  let base = Masc_domain.task_to_yojson task in
  (match
     base
     |> set_json_member "execution_links" (`Assoc [])
     |> Masc_domain.task_of_yojson
   with
   | Ok decoded ->
     Alcotest.(check bool)
       "empty execution links stay unlinked"
       true
       (decoded.execution_links = Masc_domain.no_execution_links)
   | Error error ->
     Alcotest.failf "empty execution_links must remain valid: %s" error);
  List.iter
    (fun malformed ->
       match
         base
         |> set_json_member "execution_links" malformed
         |> Masc_domain.task_of_yojson
       with
       | Error _ -> ()
       | Ok _ ->
         Alcotest.failf
           "malformed execution_links was silently defaulted: %s"
           (Yojson.Safe.to_string malformed))
    [ `Null
    ; `String "op-1"
    ; `Assoc [ "operation_id", `Int 7 ]
    ; `Assoc [ "unknown", `String "value" ]
    ]
;;

let test_predecessor_codec_absent_and_malformed () =
  (* Encoder omits the key when no predecessor exists. *)
  let without =
    gc_make_task ~id:"task-c1" ~created_at:gc_ancient_ts ~status:Masc_domain.Todo
  in
  let json = Masc_domain.task_to_yojson without in
  let keys = match json with `Assoc kvs -> List.map fst kvs | _ -> [] in
  Alcotest.(check bool)
    "key omitted when None"
    false
    (List.mem "predecessor_task_id" keys);
  (* Absent key decodes to None. *)
  (match Masc_domain.task_of_yojson json with
   | Ok t ->
     Alcotest.(check (option string)) "absent -> None" None t.predecessor_task_id
   | Error e -> Alcotest.fail ("decode without key failed: " ^ e));
  (* Present string value round-trips. *)
  let with_link = { without with predecessor_task_id = Some "task-000" } in
  (match Masc_domain.task_of_yojson (Masc_domain.task_to_yojson with_link) with
   | Ok t ->
     Alcotest.(check (option string))
       "round-trip"
       (Some "task-000")
       t.predecessor_task_id
   | Error e -> Alcotest.fail ("round-trip decode failed: " ^ e));
  (* A non-string value does not define a predecessor edge. *)
  let malformed =
    match json with
    | `Assoc kvs -> `Assoc (kvs @ [ "predecessor_task_id", `Int 7 ])
    | other -> other
  in
  match Masc_domain.task_of_yojson malformed with
  | Ok t ->
    Alcotest.(check (option string)) "malformed -> None" None t.predecessor_task_id
  | Error e -> Alcotest.fail ("malformed value dropped the task: " ^ e)
;;

(* ============================================================ *)
(* Test Runner                                                   *)
(* ============================================================ *)

let () =
  Random.init 42;
  Alcotest.run
    "Workspace Coverage"
    [ (* === Batch Operations === *)
      ( "batch"
      , [ Alcotest.test_case "add tasks" `Quick test_batch_add_tasks
        ; Alcotest.test_case "empty list" `Quick test_batch_add_empty_list
        ; Alcotest.test_case "single task" `Quick test_batch_add_single_task
        ; Alcotest.test_case
            "preserves priorities"
            `Quick
            test_batch_add_preserves_priorities
        ] )
    ; (* === Status === *)
      ( "status"
      , [ Alcotest.test_case
            "hides stale current_task on read without writing"
            `Quick
            test_status_hides_stale_agent_current_task_without_writing
        ] )
    ; (* === Claim Next === *)
      ( "claim_next"
      , [ Alcotest.test_case "basic" `Quick test_claim_next_basic
        ; Alcotest.test_case "priority order" `Quick test_claim_next_priority_order
        ; Alcotest.test_case "empty backlog" `Quick test_claim_next_empty_backlog
        ; Alcotest.test_case "all claimed" `Quick test_claim_next_all_claimed
        ; Alcotest.test_case
            "skips done/cancelled"
            `Quick
            test_claim_next_skips_done_and_cancelled
        ; Alcotest.test_case
            "terminal-only backlog"
            `Quick
            test_claim_next_terminal_only_backlog
        ; Alcotest.test_case "consecutive" `Quick test_claim_next_consecutive
        ; Alcotest.test_case
            "reconciles stale current_task"
            `Quick
            test_claim_next_reconciles_stale_agent_current_task
        ; Alcotest.test_case
            "claims another task while holding one"
            `Quick
            test_claim_next_claims_another_task_while_holding_one
        ; Alcotest.test_case
            "completed task is terminal"
            `Quick
            test_claim_next_done_task_is_terminal
        ; Alcotest.test_case
            "release cycles keep the task claimable"
            `Quick
            test_release_cycles_keep_the_task_claimable
        ] )
    ; (* === Update Priority === *)
      ( "update_priority"
      , [ Alcotest.test_case "basic" `Quick test_update_priority
        ; Alcotest.test_case "nonexistent" `Quick test_update_priority_nonexistent
        ; Alcotest.test_case "negative" `Quick test_update_priority_negative
        ; Alcotest.test_case
            "corrupt backlog is an error"
            `Quick
            test_update_priority_corrupt_backlog_is_error
        ] )
    ; (* === Cancel Task === *)
      ( "cancel"
      , [ Alcotest.test_case "todo task" `Quick test_cancel_task_todo
        ; Alcotest.test_case "claimed by self" `Quick test_cancel_task_claimed_by_self
        ; Alcotest.test_case "claimed by other" `Quick test_cancel_task_claimed_by_other
        ; Alcotest.test_case "nonexistent" `Quick test_cancel_task_nonexistent
        ; Alcotest.test_case "done task" `Quick test_cancel_done_task
        ] )
    ; (* === Transition Task === *)
      ( "transition"
      , [ Alcotest.test_case "claim" `Quick test_transition_claim
        ; Alcotest.test_case "start" `Quick test_transition_start
        ; Alcotest.test_case "release" `Quick test_transition_release
        ; Alcotest.test_case
            "release rejects non-owner"
            `Quick
            test_transition_release_rejects_non_owner
        ; Alcotest.test_case
            "operator recovery requires exact owner and version"
            `Quick
            test_operator_task_recovery_requires_exact_owner_and_version
        ; Alcotest.test_case
            "release rejects name-shape aliases"
            `Quick
            test_transition_release_rejects_name_shape_aliases
        ; Alcotest.test_case "release todo no-op" `Quick test_transition_release_todo_noop
        ; Alcotest.test_case "invalid" `Quick test_transition_invalid
        ; Alcotest.test_case
            "submit_for_verification requires notes"
            `Quick
            test_transition_submit_for_verification_requires_notes
        ; Alcotest.test_case "submit refusal retains typed lifecycle authority" `Quick
            test_transition_submit_typed_refusals
        ; Alcotest.test_case "version mismatch" `Quick test_transition_version_mismatch
        ; Alcotest.test_case "done idempotent" `Quick test_transition_done_idempotent
        ; Alcotest.test_case "cancel idempotent" `Quick test_transition_cancel_idempotent
        ] )
    ; (* === Observability === *)
      ( "observability"
      , [ Alcotest.test_case
            "join leave fan-out"
            `Quick
            test_join_leave_emit_observability
        ; Alcotest.test_case
            "task transitions fan-out"
            `Quick
            test_task_transitions_emit_observability
        ; Alcotest.test_case "terminal Task duration coverage in telemetry" `Quick
            test_terminal_telemetry_preserves_duration_coverage
        ; Alcotest.test_case
            "task activity actor kind is explicit"
            `Quick
            test_task_activity_uses_explicit_actor_kind
        ; Alcotest.test_case
            "claimed done fan-out"
            `Quick
            test_transition_done_from_claimed_emits_observability
        ; Alcotest.test_case
            "claim_next while holding a task no release fan-out"
            `Quick
            test_claim_next_while_holding_does_not_emit_release_observability
        ] )
    ; (* === Raw Data Accessors === *)
      ( "raw_data"
      , [ Alcotest.test_case "get tasks raw" `Quick test_get_tasks_raw
        ; Alcotest.test_case "get tasks raw empty" `Quick test_get_tasks_raw_empty
        ; Alcotest.test_case "get agents raw" `Quick test_get_agents_raw
        ; Alcotest.test_case
            "get active agents falls back to state"
            `Quick
            test_get_active_agents_falls_back_to_state_when_agent_files_missing
        ; Alcotest.test_case
            "get active agents merges state and file-backed"
            `Quick
            test_get_active_agents_merges_state_with_file_backed_agents
        ; Alcotest.test_case
            "get active agents filters inactive runtime agents"
            `Quick
            test_get_active_agents_filters_inactive_runtime_agents
        ; Alcotest.test_case
            "a roster read that failed is named beside the roster"
            `Quick
            test_roster_read_failure_is_reported_beside_the_roster
        ; Alcotest.test_case
            "refusal says whether the name is an agent"
            `Quick
            test_refusal_says_whether_the_name_is_an_agent
        ; Alcotest.test_case
            "refusal roster is empty without names"
            `Quick
            test_absent_roster_clause_is_empty_without_names
        ; Alcotest.test_case
            "refusal roster sorts and drops repeats"
            `Quick
            test_absent_roster_clause_sorts_and_drops_repeats
        ; Alcotest.test_case
            "refusal roster stops at the limit and counts the rest"
            `Quick
            test_absent_roster_clause_stops_at_the_limit_and_counts_the_rest
        ; Alcotest.test_case "get messages raw" `Quick test_get_messages_raw
        ; Alcotest.test_case "is agent joined" `Quick test_is_agent_session_bound
        ] )
    ; (* === Result Variants === *)
      ( "result_variants"
      , [ Alcotest.test_case
            "transition done success"
            `Quick
            test_transition_done_r_success
        ; Alcotest.test_case
            "transition done not claimed"
            `Quick
            test_transition_done_r_not_claimed
        ; Alcotest.test_case
            "transition done not found"
            `Quick
            test_transition_done_r_not_found
        ; Alcotest.test_case "claim_task_r success" `Quick test_claim_task_r_success
        ; Alcotest.test_case
            "claim_task_r blocks default completed task"
            `Quick
            test_claim_task_r_blocks_done_default_policy
        ; Alcotest.test_case
            "claim_task_r already claimed"
            `Quick
            test_claim_task_r_already_claimed
        ; Alcotest.test_case
            "claim_task_r rejects cancelled task as terminal"
            `Quick
            test_claim_task_r_cancelled_is_terminal
        ] )
    ; (* === GC === *)
      ( "gc"
      , [ Alcotest.test_case "no cleanup" `Quick test_gc_no_cleanup_needed
        ; Alcotest.test_case "with tasks" `Quick test_gc_with_tasks
        ; Alcotest.test_case
            "preserves awaiting_verification"
            `Quick
            test_gc_preserves_awaiting_verification
        ; Alcotest.test_case
            "ages a task by when it ended"
            `Quick
            test_gc_ages_a_task_by_when_it_ended
        ; Alcotest.test_case
            "restores orphaned non-terminal from archive"
            `Quick
            test_gc_restores_orphaned_nonterminal_from_archive
        ; Alcotest.test_case
            "restore reports a task kind readers parse"
            `Quick
            test_gc_restore_reports_a_task_kind_readers_parse
        ; Alcotest.test_case
            "restored task preserves old messages same pass"
            `Quick
            test_gc_restored_task_preserves_old_messages_same_pass
        ; Alcotest.test_case
            "archives terminal tasks"
            `Quick
            test_gc_archives_terminal_tasks
        ; Alcotest.test_case "moves only unambiguous identities" `Quick
            test_gc_moves_only_unambiguous_rows
        ; Alcotest.test_case "GC retains every disputed reference" `Quick
            test_gc_retains_every_disputed_message
        ; Alcotest.test_case "GC cannot restore invalid or deleted work" `Quick
            test_gc_cannot_restore_invalid_or_deleted_work
        ; Alcotest.test_case "rechecks archive after restoring before cleanup" `Quick
            test_gc_rechecks_rows_before_dropping_a_restored_task
        ; Alcotest.test_case
            "archives before it commits the backlog"
            `Quick
            test_gc_archives_before_it_commits_the_backlog
        ; Alcotest.test_case
            "stops before the backlog when the archive is unreadable"
            `Quick
            test_gc_stops_before_the_backlog_when_the_archive_is_unreadable
        ; Alcotest.test_case
            "stops when the archive cannot be read to drop a restored task"
            `Quick
            test_gc_stops_when_the_archive_cannot_be_read_to_drop_a_restored_task
        ; Alcotest.test_case
            "archives over a same-id row that does not decode"
            `Quick
            test_gc_archives_over_a_same_id_row_that_does_not_decode
        ; Alcotest.test_case
            "archives a finished task over its stale orphan copy"
            `Quick
            test_gc_archives_a_finished_task_over_its_stale_orphan_copy
        ; Alcotest.test_case
            "queued GC preserves a newly terminal archive row"
            `Quick
            test_gc_queued_pass_preserves_new_terminal_archive
        ; Alcotest.test_case
            "restore holds backlog lock through archive cleanup"
            `Quick
            test_gc_restore_holds_backlog_lock_through_archive_cleanup
        ] )
    ; (* === Task ID Parsing === *)
      ( "task_id"
      , [ Alcotest.test_case "valid" `Quick test_task_id_to_int_valid
        ; Alcotest.test_case "large" `Quick test_task_id_to_int_large
        ; Alcotest.test_case "invalid prefix" `Quick test_task_id_to_int_invalid_prefix
        ; Alcotest.test_case "empty" `Quick test_task_id_to_int_empty
        ; Alcotest.test_case "only prefix" `Quick test_task_id_to_int_only_prefix
        ; Alcotest.test_case
            "durable history high-water mark"
            `Quick
            test_next_task_number_includes_durable_event_history
        ; Alcotest.test_case "allocated on the pool" `Quick
            test_task_number_is_allocated_on_the_pool
        ; Alcotest.test_case "reserves padded ids and the whole batch" `Quick
            test_task_number_reserves_aliases_and_entire_batch
        ; Alcotest.test_case "archive read rejects a hidden id alias" `Quick
            test_archive_lookup_refuses_hidden_alias
        ; Alcotest.test_case
            "durable history unreadable or broken file rejects id reuse"
            `Quick
            test_next_task_number_rejects_unreadable_or_broken_event_history
        ] )
    ; (* === Archive === *)
      ( "archive"
      , [ Alcotest.test_case "append tasks" `Quick test_append_archive_tasks
        ; Alcotest.test_case "rejects ambiguous write targets" `Quick
            test_archive_writers_refuse_ambiguous_targets
        ; Alcotest.test_case
            "append refuses a file that is not an archive"
            `Quick
            test_append_archive_tasks_refuses_a_file_that_is_not_an_archive
        ; Alcotest.test_case "drop refuses a file that is not an archive" `Quick
            test_drop_archive_tasks_refuses_a_file_that_is_not_an_archive
        ; Alcotest.test_case
            "append keeps the rows it does not replace"
            `Quick
            test_append_archive_tasks_keeps_the_rows_it_does_not_replace
        ; Alcotest.test_case
            "append replaces a row that does not decode"
            `Quick
            test_append_archive_tasks_replaces_a_row_that_does_not_decode
        ; Alcotest.test_case
            "append creates a missing archive"
            `Quick
            test_append_archive_tasks_creates_the_archive
        ] )
    ; ( "revision"
      , [ Alcotest.test_case
            "version bumps exactly once per commit"
            `Quick
            test_backlog_version_monotonic_per_commit
        ; Alcotest.test_case
            "decode: missing or corrupt version fails closed"
            `Quick
            test_backlog_version_decode_contract
        ] )
    ; (* === predecessor_task_id === *)
      ( "predecessor"
      , [ Alcotest.test_case "unknown rejected" `Quick test_predecessor_unknown_rejected
        ; Alcotest.test_case
            "non-terminal rejected"
            `Quick
            test_predecessor_non_terminal_rejected
        ; Alcotest.test_case
            "terminal accepted and persisted"
            `Quick
            test_predecessor_terminal_accepted_and_persisted
        ; Alcotest.test_case
            "blank treated as none"
            `Quick
            test_predecessor_blank_treated_as_none
        ; Alcotest.test_case
            "codec absent and malformed"
            `Quick
            test_predecessor_codec_absent_and_malformed
        ] )
    ; ( "task contract vs execution links"
      , [ Alcotest.test_case
            "creation without a contract keeps None"
            `Quick
            test_task_without_contract_keeps_none
        ; Alcotest.test_case
            "linking leaves a stated contract alone"
            `Quick
            test_link_execution_artifacts_leaves_contract_alone
        ; Alcotest.test_case
            "linking does not create a contract"
            `Quick
            test_link_execution_artifacts_does_not_create_a_contract
        ; Alcotest.test_case "Keeper Task links follow the admitted execution"
            `Quick test_keeper_task_links_follow_admitted_execution
        ; Alcotest.test_case
            "execution_links codec omits the empty value"
            `Quick
            test_execution_links_codec_omits_empty
        ; Alcotest.test_case
            "malformed execution links are rejected"
            `Quick
            test_task_codec_rejects_malformed_execution_links
        ] )
    ]
;;

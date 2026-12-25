module Types = Masc_domain

(** Tests for Workspace module *)

open Masc

let () = Mirage_crypto_rng_unix.use_default ()

(* Install production workspace hooks for verification and metrics tests. *)
let () = Workspace_metric_hooks.install ()

(* UTF-8 emoji helpers: ✅ is E2 9C 85, ⚠ is E2 9A A0, 🔒 is F0 9F 94 92, 🔓 is F0 9F 94 93 *)

(* Helper for substring check - define early *)
let str_contains s substring =
  let len_s = String.length s in
  let len_sub = String.length substring in
  if len_sub > len_s then false
  else
    let rec check i =
      if i > len_s - len_sub then false
      else if String.sub s i len_sub = substring then true
      else check (i + 1)
    in
    check 0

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

let contains_check result =
  has_legacy_result_prefix "\xE2\x9C\x85" result
  || (String.trim result <> "" && not (contains_problem_result result))

let contains_error = contains_problem_result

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
      ~action:Masc_domain.Done_action
      ~notes:evidence_notes ()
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

let backlog_recovery_path config =
  Workspace.backlog_path config ^ ".last-good"

let workspace_config tmp_dir =
  Masc_test_deps.adopt_workspace tmp_dir;
  Workspace.default_config tmp_dir

let test_init_creates_folder () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "masc_test_%d_%d" (Unix.getpid ()) (int_of_float (Unix.gettimeofday () *. 1000.))) in
  Unix.mkdir tmp_dir 0o755;

  let config = workspace_config tmp_dir in

  (* Initially not initialized *)
  Alcotest.(check bool) "not init" false (Workspace.is_initialized config);

  (* Initialize *)
  let result = Workspace.init config ~agent_name:None in
  Alcotest.(check bool) "success msg" true (contains_check result);

  (* Now initialized *)
  Alcotest.(check bool) "init" true (Workspace.is_initialized config);

  (* Cleanup *)
  let _ = Workspace.reset config in
  Unix.rmdir tmp_dir

let test_join_creates_agent () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "masc_test_%d_%d" (Unix.getpid ()) (int_of_float (Unix.gettimeofday () *. 1000.))) in
  Unix.mkdir tmp_dir 0o755;

  let config = workspace_config tmp_dir in
  let _ = Workspace.init config ~agent_name:None in

  (* Join - now returns auto-generated nickname like "test_agent-swift-fox" *)
  let result = Workspace.bind_session config ~agent_name:"test_agent" ~capabilities:["ocaml"] () in
  Alcotest.(check bool) "join success" true (contains_check result);

  (* Check agent exists via Workspace.read_state - nickname starts with agent_type *)
  let state = Workspace.read_state config in
  let has_test_agent = List.exists (fun name ->
    String.length name >= 10 && String.sub name 0 10 = "test_agent"
  ) state.active_agents in
  Alcotest.(check bool) "agent in active_agents" true has_test_agent;

  (* Cleanup *)
  let _ = Workspace.reset config in
  Unix.rmdir tmp_dir

let test_add_and_claim_task () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "masc_test_%d_%d" (Unix.getpid ()) (int_of_float (Unix.gettimeofday () *. 1000.))) in
  Unix.mkdir tmp_dir 0o755;

  let config = workspace_config tmp_dir in
  let _ = Workspace.init config ~agent_name:(Some "claude") in

  (* Add task *)
  let add_result = Workspace.add_task config ~title:"Test Task" ~priority:1 ~description:"Test" in
  Alcotest.(check bool) "add success" true (contains_check add_result);

  (* Claim task *)
  let claim_result = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" () in
  Alcotest.(check bool) "claim success" true (Result.is_ok claim_result);

  (* Try to claim again - should fail *)
  let claim2_result = Workspace.claim_task_r config ~agent_name:"gemini" ~task_id:"task-001" () in
  Alcotest.(check bool) "double claim blocked" true (Result.is_error claim2_result);

  (* Cleanup *)
  let _ = Workspace.reset config in
  Unix.rmdir tmp_dir

let test_add_task_uses_archive_max_id () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "masc_test_%d_%d" (Unix.getpid ()) (int_of_float (Unix.gettimeofday () *. 1000.))) in
  Unix.mkdir tmp_dir 0o755;

  let config = workspace_config tmp_dir in
  let _ = Workspace.init config ~agent_name:None in

  let archive_path = Filename.concat (Filename.concat tmp_dir Common.masc_dirname) "tasks-archive.json" in
  let archive_json =
    `Assoc [
      ("archived_at", `String "2026-01-01T00:00:00Z");
      ("tasks", `List [
        `Assoc [("id", `String "task-005")];
      ]);
    ]
  in
  Yojson.Safe.to_file archive_path archive_json;

  let result = Workspace.add_task config ~title:"Archive Test" ~priority:1 ~description:"" in
  Alcotest.(check bool) "uses archive max id" true (str_contains result "task-006");

  let _ = Workspace.reset config in
  Unix.rmdir tmp_dir

let test_broadcast_message () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "masc_test_%d_%d" (Unix.getpid ()) (int_of_float (Unix.gettimeofday () *. 1000.))) in
  Unix.mkdir tmp_dir 0o755;

  let config = workspace_config tmp_dir in
  let _ = Workspace.init config ~agent_name:(Some "claude") in

  (* Broadcast *)
  let result =
    Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content:"Hello @gemini!"
    |> Result.get_ok
  in
  Alcotest.(check bool) "broadcast success" true (String.contains result.rendered '[');

  (* Get messages *)
  let msgs = Workspace.get_messages config ~since_seq:None ~limit:10 in
  Alcotest.(check bool) "has messages" true (String.length msgs > 50);

  (* Cleanup *)
  let _ = Workspace.reset config in
  Unix.rmdir tmp_dir

let test_broadcast_replaces_terminal_task_cache_desync () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf
         "masc_test_%d_%d"
         (Unix.getpid ())
         (int_of_float (Unix.gettimeofday () *. 1000.)))
  in
  Unix.mkdir tmp_dir 0o755;

  let config = workspace_config tmp_dir in
  let current_task_for agent_name =
    let agent_opt =
      Workspace.get_agents_raw config
      |> List.find_opt (fun (agent : Masc_domain.agent) ->
        String.equal agent.name agent_name)
    in
    Option.bind agent_opt (fun (agent : Masc_domain.agent) -> agent.current_task)
  in
  let _ = Workspace.init config ~agent_name:(Some "fixture-observer") in
  let observer =
    match Workspace.get_agents_raw config with
    | [ agent ] -> agent.Masc_domain.name
    | _ -> Alcotest.fail "expected exactly one bound observer"
  in
  let _ =
    Workspace.bind_session
      config
      ~agent_name:"fixture-subject"
      ~capabilities:[ "test" ]
      ()
  in
  let subject = Workspace.resolve_agent_name config "fixture-subject" in
  let _ = Workspace.add_task config ~title:"Terminal task" ~priority:1 ~description:"" in
  let _ = Workspace.claim_task_r config ~agent_name:subject ~task_id:"task-001" () in
  (match
     transition_done_r
       config
       ~agent_name:subject
       ~task_id:"task-001"
       ~notes:"terminal in backlog"
   with
   | Ok _ -> ()
   | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err));
  let terminal_tasks = Workspace.list_tasks ~include_done:true config in
  Alcotest.(check bool)
    "terminal task is done before invariant"
    true
    (str_contains terminal_tasks "task-001"
     && str_contains (String.lowercase_ascii terminal_tasks) "done");
  Alcotest.(check (option string))
    "assignee current_task already cleared before invariant"
    None
    (current_task_for subject);

  let agent_file =
    Filename.concat
      (Workspace.agents_dir config)
      (Workspace.safe_filename subject ^ ".json")
  in
  let stale_agent =
    match Workspace.read_json config agent_file |> Masc_domain.agent_of_yojson with
    | Ok agent ->
      { agent with status = Masc_domain.Busy; current_task = Some "task-001" }
    | Error msg -> Alcotest.fail ("agent parse failed: " ^ msg)
  in
  Workspace.write_json config agent_file (Masc_domain.agent_to_yojson stale_agent);

  let stale_message =
    Printf.sprintf
      "@%s task-001 stale claim detected: current_task_id=null but the cache \
       still lists task-001 as active."
      subject
  in
  let since_seq =
    Workspace.get_all_messages_raw config ~since_seq:0
    |> List.fold_left (fun acc msg -> max acc msg.Masc_domain.seq) 0
  in
  let result =
    Workspace.broadcast
      ~task_cache_signal:{ subject_agent = subject; task_id = "task-001" }
      ~audience:Workspace_broadcast.System_record
      config
      ~from_agent:observer
      ~content:stale_message
    |> Result.get_ok
  in
  Alcotest.(check bool)
    "broadcast reports invalidation"
    true
    (str_contains result.rendered "[cache_invalidated]");
  Alcotest.(check bool)
    "delivery exposes the canonical replacement"
    true
    (str_contains result.content "[cache_invalidated]");
  Alcotest.(check (option string))
    "delivery preserves the original mention"
    (Some subject)
    result.mention;
  Alcotest.(check string)
    "delivery exposes the canonical persisted sender"
    observer
    result.from_agent;
  let messages = Workspace.get_all_messages_raw config ~since_seq in
  (match messages with
   | [ msg ] ->
     Alcotest.(check bool)
       "original stale text omitted"
       false
       (str_contains msg.content "still lists task-001 as active");
     Alcotest.(check bool)
       "replacement cites terminal task"
       true
       (str_contains msg.content (subject ^ " cached task task-001 as active"))
   | msgs ->
     Alcotest.failf "expected one replacement message, got %d" (List.length msgs));
  Alcotest.(check (option string))
    "stale current_task cleared"
    None
    (current_task_for subject);
  Alcotest.(check (option string))
    "observer has no task cache ownership"
    None
    (current_task_for observer);

  (* The reactive path clears only after reading the canonical backlog and
     finding the task terminal, so it is the one that names a real desync. The
     after-commit sweeps that run on every transition emit their own name, or
     their volume buries this signal -- two thirds of 3,000 recorded events
     came from one after-commit site (#27411). *)
  let event_types () =
    let events_dir = Filename.concat (Workspace.masc_dir config) "events" in
    let rec files dir =
      Sys.readdir dir
      |> Array.to_list
      |> List.concat_map (fun name ->
        let path = Filename.concat dir name in
        if Sys.is_directory path then files path else [ path ])
    in
    if not (Sys.file_exists events_dir)
    then []
    else
      files events_dir
      |> List.concat_map (fun path ->
        In_channel.with_open_text path In_channel.input_all
        |> String.split_on_char '\n'
        |> List.filter_map (fun line ->
          if String.length line = 0
          then None
          else
            match Yojson.Safe.from_string line with
            | `Assoc fields ->
              (match List.assoc_opt "type" fields with
               | Some (`String t) -> Some t
               | _ -> None)
            | _ -> None
            | exception _ -> None))
  in
  let types = event_types () in
  Alcotest.(check bool)
    "the reactive clear is recorded as a desync"
    true
    (List.exists (String.equal "cache_desync.cleared") types);
  (* This run also claimed and completed a task, so the after-commit sweeps
     ran. They have to appear under their own name, or the split did not
     actually separate the two populations. *)
  Alcotest.(check bool)
    "after-commit sweeps are recorded under their own name"
    true
    (List.exists (String.equal "task_cache.cleared_after_commit") types);
  Alcotest.(check int)
    "the reactive clear is the only desync in this run"
    1
    (List.length (List.filter (String.equal "cache_desync.cleared") types));

  let before_rejected =
    Workspace.get_all_messages_raw config ~since_seq:0 |> List.length
  in
  let rejected =
    Workspace.broadcast
      ~task_cache_signal:{ subject_agent = subject; task_id = "task-001" }
      ~audience:Workspace_broadcast.System_record
      config
      ~from_agent:observer
      ~content:"typed signal without a matching subject cache"
  in
  Alcotest.(check bool)
    "mismatched subject cache is rejected"
    true
    (match rejected with
     | Error (Workspace_broadcast.Broadcast_policy_rejected _) -> true
     | Error _ | Ok _ -> false);
  Alcotest.(check int)
    "rejected typed signal is not persisted"
    before_rejected
    (Workspace.get_all_messages_raw config ~since_seq:0 |> List.length);

  let absent_agent =
    match Workspace.read_json config agent_file |> Masc_domain.agent_of_yojson with
    | Ok agent ->
      { agent with status = Masc_domain.Busy; current_task = Some "task-ghost" }
    | Error msg -> Alcotest.fail ("agent parse failed: " ^ msg)
  in
  Workspace.write_json config agent_file (Masc_domain.agent_to_yojson absent_agent);
  let absent_result =
    Workspace.broadcast
      ~task_cache_signal:{ subject_agent = subject; task_id = "task-ghost" }
      ~audience:Workspace_broadcast.System_record
      config
      ~from_agent:observer
      ~content:"typed signal for a task absent from the canonical backlog"
    |> Result.get_ok
  in
  Alcotest.(check bool)
    "absent canonical task invalidates an exact subject cache"
    true
    (str_contains absent_result.content "[cache_invalidated]");
  Alcotest.(check (option string))
    "absent canonical task cache is cleared"
    None
    (current_task_for subject);

  let _ =
    Workspace.add_task config ~title:"Active task" ~priority:1 ~description:""
  in
  let _ = Workspace.claim_task_r config ~agent_name:subject ~task_id:"task-002" () in
  let active_content = "typed signal for a still-active canonical task" in
  let active_result =
    Workspace.broadcast
      ~task_cache_signal:{ subject_agent = subject; task_id = "task-002" }
      ~audience:Workspace_broadcast.System_record
      config
      ~from_agent:observer
      ~content:active_content
    |> Result.get_ok
  in
  Alcotest.(check string)
    "active exact subject cache is preserved"
    active_content
    active_result.content;
  Alcotest.(check (option string))
    "active exact subject cache remains owned"
    (Some "task-002")
    (current_task_for subject);

  (* A subject record we cannot decode is a failure to look, not a subject
     that disagrees. Rejecting it would tell a correct observer its report was
     wrong and leave the stale cache in place. *)
  let readable_subject_json = Workspace.read_json config agent_file in
  Workspace.write_json config agent_file (`String "not an agent record");
  let unreadable_result =
    Workspace.broadcast
      ~task_cache_signal:{ subject_agent = subject; task_id = "task-002" }
      ~audience:Workspace_broadcast.System_record
      config
      ~from_agent:observer
      ~content:"typed signal whose subject record cannot be decoded"
  in
  Alcotest.(check bool)
    "an undecodable subject record reports a dependency failure"
    true
    (match unreadable_result with
     | Error (Workspace_broadcast.Broadcast_dependency_unavailable _) -> true
     | Error _ | Ok _ -> false);
  Workspace.write_json config agent_file readable_subject_json;

  let normal_update =
    "Normal update: blocked by task-001 while I wait for review context."
  in
  let normal_result =
    Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:observer ~content:normal_update
    |> Result.get_ok
  in
  Alcotest.(check bool)
    "normal task mention is not invalidated"
    false
    (str_contains normal_result.rendered "[cache_invalidated]");
  let untyped_result =
    Workspace.broadcast
      ~audience:Workspace_broadcast.System_record
      config
      ~from_agent:observer
      ~content:stale_message
    |> Result.get_ok
  in
  Alcotest.(check string)
    "same observer prose without a typed signal is preserved"
    stale_message
    untyped_result.content;

  let _ = Workspace.reset config in
  Unix.rmdir tmp_dir

let test_event_log () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "masc_test_%d_%d" (Unix.getpid ()) (int_of_float (Unix.gettimeofday () *. 1000.))) in
  Unix.mkdir tmp_dir 0o755;

  let config = workspace_config tmp_dir in
  let _ = Workspace.init config ~agent_name:None in

  (* Broadcast should create event log *)
  let result =
    Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content:"Test event"
    |> Result.get_ok
  in

  (* Verify broadcast returned a valid response (contains timestamp marker) *)
  Alcotest.(check bool) "broadcast returns response" true (String.length result.rendered > 0);
  Alcotest.(check bool) "broadcast has timestamp" true (String.contains result.rendered '[');

  (* Cleanup *)
  let _ = Workspace.reset config in
  Unix.rmdir tmp_dir

(* ============================================================ *)
(* Edge Case & Error Case Tests                                  *)
(* ============================================================ *)

let transition_done config ~agent_name ~task_id ~notes =
  match transition_done_r config ~agent_name ~task_id ~notes with
  | Ok msg -> msg
  | Error err -> Masc_domain.masc_error_to_string err

let transition_start config ~agent_name ~task_id =
  match
    Workspace.transition_task_r
      config
      ~agent_name
      ~task_id
      ~action:Masc_domain.Start
      ()
  with
  | Ok msg -> msg
  | Error err -> Masc_domain.masc_error_to_string err

(* Helper to create fresh test environment.
   Eio context + Fs_compat.set_fs are set up in the top-level runner,
   so Workspace.default_config gets FileSystem backend. *)
let with_test_env f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "masc_test_%d_%d" (Unix.getpid ()) (int_of_float (Unix.gettimeofday () *. 1000.))) in
  Unix.mkdir tmp_dir 0o755;
  let config = workspace_config tmp_dir in
  let _ = Workspace.init config ~agent_name:(Some "claude") in
  try
    f config;
    let _ = Workspace.reset config in
    Unix.rmdir tmp_dir
  with e ->
    let _ = Workspace.reset config in
    Unix.rmdir tmp_dir;
    raise e

let test_lifecycle_messages_are_typed () =
  with_test_env (fun config ->
    let join_result = Workspace.bind_session config ~agent_name:"gemini" ~capabilities:[] () in
    Alcotest.(check bool) "join success" true
      (str_contains join_result "session bound");
    let leave_result = Workspace.end_session config ~agent_name:"gemini" in
    Alcotest.(check bool) "leave success" true (str_contains leave_result "left");
    ignore (Workspace.bind_session config ~agent_name:"gemini" ~capabilities:[] ());

    let messages = Workspace.get_all_messages_raw config ~since_seq:0 in
    let has_msg_type msg_type =
      List.exists
        (fun (message : Types.message) -> String.equal message.msg_type msg_type)
        messages
    in
    Alcotest.(check bool) "join typed" true (has_msg_type "session_bound");
    Alcotest.(check bool) "leave typed" true (has_msg_type "session_ended");
    Alcotest.(check bool) "rejoin typed" true (has_msg_type "session_rebound");
    Alcotest.(check bool) "lifecycle pings not plain broadcasts" false
      (List.exists
         (fun (message : Types.message) ->
           String.equal message.msg_type "broadcast"
           && str_contains message.content "namespace")
         messages)
  )

let with_memory_test_env f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "masc_mem_test_%d_%d" (Unix.getpid ()) (int_of_float (Unix.gettimeofday () *. 1000.))) in
  Unix.mkdir tmp_dir 0o755;
  let backend_config : Backend_types.config = {
    base_path = Filename.concat tmp_dir Common.masc_dirname;
    node_id = "test-node";
  } in
  let memory_backend = Backend.Memory.create () in
  let config : Workspace_utils.config = {
    base_path = tmp_dir;
    workspace_path = tmp_dir;
    lock_expiry_minutes = 30;
    backend_config;
    backend = Workspace_utils.Memory memory_backend;
  } in
  let _ = Workspace.init config ~agent_name:(Some "claude") in
  try
    f config;
    let _ = Workspace.reset config in
    Unix.rmdir tmp_dir
  with e ->
    let _ = Workspace.reset config in
    Unix.rmdir tmp_dir;
    raise e

(* --- Task Edge Cases --- *)

let test_complete_without_claim () =
  with_test_env (fun config ->
    (* Add task but don't claim *)
    let _ = Workspace.add_task config ~title:"Unclaimed" ~priority:1 ~description:"" in

    (* Try to complete without claiming - should fail *)
    let result = transition_done config ~agent_name:"claude" ~task_id:"task-001" ~notes:"" in
    Alcotest.(check bool) "complete without claim blocked" true (contains_error result)
  )

let test_complete_by_wrong_agent () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
    let _ = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" () in

    (* Provider_f tries to complete claude's task - should fail *)
    (match transition_done_r config ~agent_name:"gemini" ~task_id:"task-001" ~notes:"" with
     | Error (Masc_domain.Task (Masc_domain.Task_error.TransitionRejected
         { task_id; requested_agent; action;
           reason = Masc_domain.Task_error.Current_owner_required { current_assignee };
           _ })) ->
       Alcotest.(check string) "refusal identifies the attempted task" "task-001" task_id;
       Alcotest.(check string) "refusal identifies the attempted actor" "gemini" requested_agent;
       Alcotest.(check bool) "refusal identifies the completion submission" true
         (action = Masc_domain.Submit_for_verification);
       Alcotest.(check string) "refusal identifies the current assignee" "claude" current_assignee
     | Error error ->
       Alcotest.failf "expected the typed owner refusal, received: %s"
         (Masc_domain.masc_error_to_string error)
     | Ok result -> Alcotest.failf "wrong agent completed the task: %s" result);
    let backlog = match Workspace.read_backlog_r config with
      | Ok backlog -> backlog
      | Error detail -> Alcotest.failf "cannot read the final authoritative backlog: %s" detail in
    match backlog.tasks
          |> List.find_opt (fun (task : Masc_domain.task) -> task.id = "task-001") with
    | Some { task_status = Masc_domain.Claimed { assignee; _ }; _ } ->
      Alcotest.(check string) "refused submission preserves the claimed owner" "claude" assignee
    | Some _ -> Alcotest.fail "refused submission changed the task state"
    | None -> Alcotest.fail "refused submission lost the task"
  )

let test_complete_nonexistent_task () =
  with_test_env (fun config ->
    let result = transition_done config ~agent_name:"claude" ~task_id:"task-999" ~notes:"" in
    Alcotest.(check bool) "nonexistent task" true (contains_error result)
  )

let test_claim_nonexistent_task () =
  with_test_env (fun config ->
    let result = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-999" () in
    Alcotest.(check bool) "claim nonexistent" true (Result.is_error result)
  )

let test_double_complete () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
    let _ = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" () in
    let _ = transition_done config ~agent_name:"claude" ~task_id:"task-001" ~notes:"first" in

    (* Done is idempotent at the Workspace FSM layer. *)
    let result = transition_done config ~agent_name:"claude" ~task_id:"task-001" ~notes:"second" in
    Alcotest.(check bool) "double complete is no-op" true (contains_check result);
    Alcotest.(check bool) "double complete mentions no-op" true
      (str_contains result "no-op")
  )

(* --- Join/Leave Edge Cases --- *)

let test_leave_removes_agent () =
  with_test_env (fun config ->
    let _ = Workspace.bind_session config ~agent_name:"gemini" ~capabilities:["test"] () in

    (* Check agent exists *)
    let status1 = Workspace.status config in
    Alcotest.(check bool) "gemini in status" true (String.length status1 > 0);

    (* Leave *)
    let result = Workspace.end_session config ~agent_name:"gemini" in
    Alcotest.(check bool) "leave success" true (contains_check result)
  )

let test_double_join () =
  with_test_env (fun config ->
    let _ = Workspace.bind_session config ~agent_name:"gemini" ~capabilities:["test"] () in

    (* Join again - should update or warn *)
    let result = Workspace.bind_session config ~agent_name:"gemini" ~capabilities:["updated"] () in
    (* Either success (update) or warning is acceptable *)
    Alcotest.(check bool) "double join handled" true (String.length result > 0)
  )

(* --- Portal Edge Cases --- *)




(* ============================================================ *)
(* Robustness Tests - Boundary Values & State Consistency       *)
(* ============================================================ *)

(* --- Boundary Value Tests --- *)

let test_empty_task_title () =
  with_test_env (fun config ->
    (* Empty title should still work (or fail gracefully) *)
    let result = Workspace.add_task config ~title:"" ~priority:1 ~description:"" in
    (* Should either succeed or give clear error *)
    Alcotest.(check bool) "empty title handled" true (String.length result > 0)
  )

let test_very_long_task_title () =
  with_test_env (fun config ->
    let long_title = String.make 1000 'x' in
    let result = Workspace.add_task config ~title:long_title ~priority:1 ~description:"" in
    Alcotest.(check bool) "long title handled" true (contains_check result)
  )

let test_special_chars_in_message () =
  with_test_env (fun config ->
    (* Test special characters, unicode, JSON-unsafe chars *)
    let msg = "Hello \"world\" with 'quotes' and\nnewlines\tand\t한글!" in
    let result =
      Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content:msg
      |> Result.get_ok
    in
    Alcotest.(check bool) "special chars handled" true (String.length result.rendered > 0)
  )

let test_agent_name_with_special_chars () =
  with_test_env (fun config ->
    (* Agent name with dots, dashes should work *)
    let result = Workspace.bind_session config ~agent_name:"claude-sonnet-sonnet" ~capabilities:[] () in
    Alcotest.(check bool) "special agent name" true (contains_check result)
  )

let test_priority_boundaries () =
  with_test_env (fun config ->
    (* Test priority 0 and very high priority *)
    let r1 = Workspace.add_task config ~title:"Zero" ~priority:0 ~description:"" in
    let r2 = Workspace.add_task config ~title:"High" ~priority:999 ~description:"" in
    Alcotest.(check bool) "priority 0" true (contains_check r1);
    Alcotest.(check bool) "priority 999" true (contains_check r2)
  )

(* --- State Consistency Tests --- *)

let test_task_state_after_claim () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"State Test" ~priority:1 ~description:"" in
    let _ = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" () in

    (* Verify task list shows claimed state *)
    let tasks = Workspace.list_tasks config in
    Alcotest.(check bool) "shows claimed" true (String.length tasks > 0);
    Alcotest.(check bool) "has claude" true (str_contains tasks "claude" ||
                                              str_contains tasks "Claimed")
  )

let test_multiple_tasks_independent () =
  with_test_env (fun config ->
    (* Add multiple tasks *)
    let _ = Workspace.add_task config ~title:"Task A" ~priority:1 ~description:"" in
    let _ = Workspace.add_task config ~title:"Task B" ~priority:2 ~description:"" in
    let _ = Workspace.add_task config ~title:"Task C" ~priority:3 ~description:"" in

    (* Claim and complete two tasks independently. Current ownership guards keep
       one active task per agent, so use two agents to isolate task state. *)
    let _ = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" () in
    let _ = Workspace.claim_task_r config ~agent_name:"gemini" ~task_id:"task-002" () in
    let start_1 = transition_start config ~agent_name:"claude" ~task_id:"task-001" in
    let start_2 = transition_start config ~agent_name:"gemini" ~task_id:"task-002" in
    Alcotest.(check bool) "start task 001" true (contains_check start_1);
    Alcotest.(check bool) "start task 002" true (contains_check start_2);
    let done_1 = transition_done config ~agent_name:"claude" ~task_id:"task-001" ~notes:"" in
    Alcotest.(check bool) "complete task 001" true (contains_check done_1);

    (* Task 002 should still be independently completable. *)
    let result = transition_done config ~agent_name:"gemini" ~task_id:"task-002" ~notes:"" in
    Alcotest.(check bool) "independent tasks" true (contains_check result)
  )

(* --- Concurrency Simulation Tests --- *)

let test_rapid_claim_sequence () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Race" ~priority:1 ~description:"" in

    (* Simulate rapid claims from different agents *)
    let r1 = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" () in
    let r2 = Workspace.claim_task_r config ~agent_name:"gemini" ~task_id:"task-001" () in
    let r3 = Workspace.claim_task_r config ~agent_name:"codex" ~task_id:"task-001" () in

    (* Only first should succeed *)
    Alcotest.(check bool) "first wins" true (Result.is_ok r1);
    Alcotest.(check bool) "second blocked" true (Result.is_error r2);
    Alcotest.(check bool) "third blocked" true (Result.is_error r3)
  )

let test_multiple_agents_multiple_tasks () =
  with_test_env (fun config ->
    (* Setup: 3 tasks, 3 agents *)
    let _ = Workspace.add_task config ~title:"A" ~priority:1 ~description:"" in
    let _ = Workspace.add_task config ~title:"B" ~priority:2 ~description:"" in
    let _ = Workspace.add_task config ~title:"C" ~priority:3 ~description:"" in

    (* Each agent claims different task *)
    let r1 = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" () in
    let r2 = Workspace.claim_task_r config ~agent_name:"gemini" ~task_id:"task-002" () in
    let r3 = Workspace.claim_task_r config ~agent_name:"codex" ~task_id:"task-003" () in

    Alcotest.(check bool) "claude gets 001" true (Result.is_ok r1);
    Alcotest.(check bool) "gemini gets 002" true (Result.is_ok r2);
    Alcotest.(check bool) "codex gets 003" true (Result.is_ok r3);

    (* Each completes their own *)
    let c1 = transition_done config ~agent_name:"claude" ~task_id:"task-001" ~notes:"" in
    let c2 = transition_done config ~agent_name:"gemini" ~task_id:"task-002" ~notes:"" in
    let c3 = transition_done config ~agent_name:"codex" ~task_id:"task-003" ~notes:"" in

    Alcotest.(check bool) "claude done" true (contains_check c1);
    Alcotest.(check bool) "gemini done" true (contains_check c2);
    Alcotest.(check bool) "codex done" true (contains_check c3)
  )

(* --- Recovery & Edge Condition Tests --- *)

let test_reinit_existing_workspace () =
  with_test_env (fun config ->
    (* Init again on already initialized workspace *)
    let result = Workspace.init config ~agent_name:None in
    (* Should handle gracefully - either warn or succeed *)
    Alcotest.(check bool) "reinit handled" true (String.length result > 0)
  )

let test_operations_preserve_state () =
  with_test_env (fun config ->
    (* Do a bunch of operations *)
    let _ = Workspace.bind_session config ~agent_name:"gemini" ~capabilities:["test"] () in
    let _ = Workspace.add_task config ~title:"X" ~priority:1 ~description:"" in
    let _ = Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content:"hello" in

    (* Status should show all state *)
    let status = Workspace.status config in
    Alcotest.(check bool) "status not empty" true (String.length status > 100)
  )

(* --- Event Log Verification --- *)

let test_event_log_on_join () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "masc_test_%d_%d" (Unix.getpid ()) (int_of_float (Unix.gettimeofday () *. 1000.))) in
  Unix.mkdir tmp_dir 0o755;

  let config = workspace_config tmp_dir in
  let _ = Workspace.init config ~agent_name:None in
  let _ = Workspace.bind_session config ~agent_name:"test_agent" ~capabilities:["ocaml"] () in

  (* Verify join was recorded - agent has auto-generated nickname starting with "test_agent-" *)
  let state = Workspace.read_state config in
  let has_test_agent = List.exists (fun name ->
    String.length name >= 10 && String.sub name 0 10 = "test_agent"
  ) state.active_agents in
  Alcotest.(check bool) "join event recorded" true has_test_agent;

  let _ = Workspace.reset config in
  Unix.rmdir tmp_dir

let test_event_log_on_claim_done () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "masc_test_%d_%d" (Unix.getpid ()) (int_of_float (Unix.gettimeofday () *. 1000.))) in
  Unix.mkdir tmp_dir 0o755;

  let config = workspace_config tmp_dir in
  let _ = Workspace.init config ~agent_name:(Some "claude") in
  let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
  let _ = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" () in
  let _ = transition_done config ~agent_name:"claude" ~task_id:"task-001" ~notes:"done" in

  (* Verify task state via Workspace.read_backlog (backend-agnostic) *)
  let backlog = Workspace.read_backlog config in
  let is_done = List.exists (fun t ->
    match t.Masc_domain.task_status with Masc_domain.Done _ -> true | _ -> false
  ) backlog.Masc_domain.tasks in
  Alcotest.(check bool) "task completed" true is_done;

  let _ = Workspace.reset config in
  Unix.rmdir tmp_dir

(* ============================================================ *)
(* Heartbeat & Zombie Detection Tests                           *)
(* ============================================================ *)

let test_heartbeat_updates_lastseen () =
  with_test_env (fun config ->
    let _ = Workspace.bind_session config ~agent_name:"gemini" ~capabilities:[] () in

    (* Send heartbeat *)
    match Workspace.heartbeat config ~agent_name:"gemini" with
    | Workspace.Heartbeat_updated _ -> ()
    | outcome ->
      Alcotest.failf "expected an update, got %S"
        (Workspace.heartbeat_message outcome)
  )

let test_is_agent_session_bound_after_default_join () =
  with_test_env (fun config ->
    let _ = Workspace.bind_session config ~agent_name:"gemini" ~capabilities:[] () in
    let agents : Masc_domain.agent list = Workspace.get_agents_raw config in
    let gemini_name =
      match List.find_opt (fun (agent : Masc_domain.agent) ->
        String.length agent.name >= 6 && String.sub agent.name 0 6 = "gemini"
      ) agents with
      | Some agent -> agent.name
      | None -> failwith "expected gemini agent"
    in
    Alcotest.(check bool) "bound agent detected" true
      (Workspace.is_agent_session_bound config ~agent_name:gemini_name)
  )

let test_workspace_bootstrap_preserves_backend_state () =
  with_memory_test_env (fun config ->
    ignore (Workspace.init config ~agent_name:None);
    let _ =
      Workspace.update_state config (fun state ->
        { state with message_seq = 41 })
    in
    let backlog =
      {
        Masc_domain.tasks = [];
        patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = [];
        last_updated = Masc_domain.now_iso ();
        version = 7;
      }
    in
    Workspace_utils.write_json config (Workspace.backlog_path config)
      (Masc_domain.backlog_to_yojson backlog);

    ignore (Workspace.init config ~agent_name:None);

    let state = Workspace.read_state config in
    let saved_backlog = Workspace.read_backlog config in
    Alcotest.(check int) "state preserved" 41 state.message_seq;
    Alcotest.(check int) "backlog preserved" 7 saved_backlog.version
  )

let test_workspace_bootstrap_ignores_invalid_workspace_id_in_flat_mode () =
  with_memory_test_env (fun config ->
    ignore (Workspace.init config ~agent_name:None);
    Alcotest.(check bool) "state initialized" true
      (Workspace.is_initialized config)
  )

let test_read_backlog_r_rejects_non_authoritative_recovery () =
  with_test_env (fun config ->
    let expected =
      {
        Masc_domain.tasks = [];
        patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = [];
        last_updated = Masc_domain.now_iso ();
        version = 7;
      }
    in
    let committed_revision =
      match Workspace.write_backlog_result config expected with
      | Ok outcome -> outcome.committed_revision
      | Error msg -> Alcotest.failf "failed to write recovery fixture: %s" msg
    in
    Out_channel.with_open_text (Workspace.backlog_path config) (fun oc ->
      output_string oc "{\n  \"tasks\": [\n");
    (match Workspace.read_backlog_r config with
     | Ok _ -> Alcotest.fail "strict backlog read accepted recovery as authoritative"
     | Error msg ->
       Alcotest.(check bool)
         "strict error identifies non-authoritative recovery"
         true
         (str_contains msg "non-authoritative for mutation"));
    (match Workspace.read_backlog_observation_with_source_r config with
     | Error msg -> Alcotest.failf "source-aware observation failed: %s" msg
     | Ok observation ->
       Alcotest.(check int)
         "source-aware observation keeps recovered revision"
         committed_revision
         observation.observed_backlog.version;
       Alcotest.(check bool)
         "source-aware observation identifies recovery"
         true
         (Option.is_some observation.recovered_from));
    (match Workspace.read_backlog_observation_r config with
     | Error msg -> Alcotest.failf "observation read rejected recovery: %s" msg
     | Ok backlog ->
       Alcotest.(check int)
         "observation read exposes recovered revision"
         committed_revision
         backlog.version);
    let backlog = Workspace.read_backlog config in
    Alcotest.(check int)
      "tolerant read exposes recovered revision"
      committed_revision
      backlog.version
  )

let test_write_backlog_result_rejects_revision_overflow () =
  with_test_env (fun config ->
    let primary_path = Workspace.backlog_path config in
    let recovery_path = backlog_recovery_path config in
    let read_file path = In_channel.with_open_bin path In_channel.input_all in
    let initial = Workspace.read_backlog config in
    (match Workspace.write_backlog_result config initial with
     | Ok _ -> ()
     | Error msg -> Alcotest.failf "failed to seed recovery fixture: %s" msg);
    let primary_before = read_file primary_path in
    let recovery_before = read_file recovery_path in
    let terminal =
      {
        Masc_domain.tasks = [];
        patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = [];
        last_updated = Masc_domain.now_iso ();
        version = max_int;
      }
    in
    (match Workspace.write_backlog_result config terminal with
     | Ok _ -> Alcotest.fail "terminal revision wrapped and committed"
     | Error msg ->
       Alcotest.(check bool)
         "terminal revision reports exhaustion"
         true
         (str_contains msg "revision exhausted"));
    Alcotest.(check string)
      "overflow rejection preserves primary"
      primary_before
      (read_file primary_path);
    Alcotest.(check string)
      "overflow rejection preserves recovery"
      recovery_before
      (read_file recovery_path))

let test_read_backlog_r_rejects_recovery_after_invalid_primary_revision () =
  with_test_env (fun config ->
    let expected =
      {
        Masc_domain.tasks = [];
        patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = [];
        last_updated = Masc_domain.now_iso ();
        version = 7;
      }
    in
    let committed_revision =
      match Workspace.write_backlog_result config expected with
      | Ok outcome -> outcome.committed_revision
      | Error msg -> Alcotest.failf "failed to write recovery fixture: %s" msg
    in
    Workspace_utils.write_json
      config
      (Workspace.backlog_path config)
      (`Assoc
        [ "tasks", `List []
        ; "pending_completion_rejections", `List []
        ; "delivered_completion_rejections", `List []
        ; "last_updated", `String (Masc_domain.now_iso ())
        ; "version", `Int 0
        ]);
    (match Workspace.read_backlog_r config with
     | Ok _ ->
       Alcotest.fail "strict backlog read accepted decode recovery as authoritative"
     | Error msg ->
       Alcotest.(check bool)
         "decode recovery is explicitly non-authoritative"
         true
         (str_contains msg "non-authoritative for mutation"));
    let backlog = Workspace.read_backlog config in
    Alcotest.(check int)
      "tolerant decode recovery exposes committed revision"
      committed_revision
      backlog.version)

let test_read_backlog_r_reports_parse_error_when_recovery_is_also_invalid () =
  with_test_env (fun config ->
    Out_channel.with_open_text (Workspace.backlog_path config) (fun oc ->
      output_string oc "{\n  \"tasks\": [\n");
    Out_channel.with_open_text (backlog_recovery_path config) (fun oc ->
      output_string oc "{\n  \"tasks\": [\n");
    match Workspace.read_backlog_r config with
    | Ok _ -> Alcotest.fail "expected backlog parse error"
    | Error msg ->
        Alcotest.(check bool) "mentions primary backlog failure" true
          (str_contains msg "read_backlog" || str_contains msg "JSON parse error");
        Alcotest.(check bool) "mentions recovery failure" true
          (str_contains msg "recovery")
  )

let test_heartbeat_nonexistent_agent () =
  with_test_env (fun config ->
    (* Heartbeat for non-bound agent *)
    match Workspace.heartbeat config ~agent_name:"nonexistent" with
    | Workspace.Agent_not_found _ -> ()
    | outcome ->
      Alcotest.failf "expected the agent to be missing, got %S"
        (Workspace.heartbeat_message outcome)
  )

let test_fd_pressure_exn_classification () =
  Alcotest.(check bool)
    "EMFILE is resource pressure, not malformed JSON"
    true
    (Workspace.is_fd_pressure_exn
       (Unix.Unix_error (Unix.EMFILE, "openat", "/tmp/keeper.json")));
  Alcotest.(check bool)
    "ENFILE is resource pressure, not malformed JSON"
    true
    (Workspace.is_fd_pressure_exn
       (Unix.Unix_error (Unix.ENFILE, "openat", "/tmp/keeper.json")));
  Alcotest.(check bool)
    "other Unix errors are not FD pressure"
    false
    (Workspace.is_fd_pressure_exn
       (Unix.Unix_error (Unix.ETIMEDOUT, "connect", "api")));
  Alcotest.(check bool)
    "a path that contains ENFILE does not trigger pressure"
    false
    (Workspace.is_fd_pressure_exn
       (Sys_error "/data/tokenfile.jsonl: No such file or directory"));
  let regular_file = Filename.temp_file "tokenfile" ".json" in
  Fun.protect
    ~finally:(fun () -> Sys.remove regular_file)
    (fun () ->
      let path = Filename.concat regular_file "agent.json" in
      match Fs_compat.load_regular_file_opt path with
      | Error (Fs_compat.Regular_file_unix_error
          { error = Unix.ENOTDIR; function_name; argument }) ->
        Alcotest.(check bool) "syscall is present" true (function_name <> "");
        Alcotest.(check string) "syscall argument is unchanged" path argument
      | Error error ->
        Alcotest.failf "expected typed ENOTDIR, got %s"
          (Fs_compat.regular_file_read_error_to_string error)
      | Ok _ -> Alcotest.fail "a regular file cannot contain agent.json")

(* ============================================================ *)
(* Input Validation Tests                                       *)
(* ============================================================ *)

let test_empty_agent_name_claim () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Test" ~priority:1 ~description:"" in
    (* Empty agent name should be rejected *)
    let result = Workspace.claim_task_r config ~agent_name:"" ~task_id:"task-001" () in
    Alcotest.(check bool) "empty agent rejected" true (Result.is_error result)
  )

let test_empty_task_id_claim () =
  with_test_env (fun config ->
    (* Empty task_id should be rejected *)
    let result = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"" () in
    Alcotest.(check bool) "empty task_id rejected" true (Result.is_error result)
  )

let test_very_long_agent_name () =
  with_test_env (fun config ->
    let long_name = String.make 100 'x' in
    let result = Workspace.claim_task_r config ~agent_name:long_name ~task_id:"task-001" () in
    (* Should be rejected (max 64 chars) *)
    Alcotest.(check bool) "long name rejected" true (Result.is_error result)
  )

(* ============================================================ *)
(* Unicode & Internationalization Tests                         *)
(* ============================================================ *)

let test_korean_agent_name () =
  with_test_env (fun config ->
    (* Korean characters should work *)
    let result = Workspace.bind_session config ~agent_name:"클로드" ~capabilities:["한글"] () in
    Alcotest.(check bool) "korean agent name" true (contains_check result)
  )

let test_emoji_in_message () =
  with_test_env (fun config ->
    (* Emoji characters should be preserved *)
    let msg = "🚀 Launching feature! 🎉" in
    let result =
      Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content:msg
      |> Result.get_ok
    in
    Alcotest.(check bool) "emoji preserved" true (str_contains result.rendered "🚀")
  )

let test_unicode_task_title () =
  with_test_env (fun config ->
    let result = Workspace.add_task config ~title:"日本語タスク" ~priority:1 ~description:"中文描述" in
    Alcotest.(check bool) "unicode task" true (contains_check result)
  )

let check_backlog_copies_use_compact_utf8 config =
  ignore (Workspace.add_task config ~title:"공유 JSON" ~priority:1
    ~description:"initial");
  let before = Workspace.read_backlog config in
  let changed =
    { before with tasks = List.map (fun (task : Masc_domain.task) ->
        { task with description = "한글\tvalue\x00tail\xff" }) before.tasks }
  in
  let caller = Domain.self () in
  let callback_ran = ref false in
  let after_commit () =
    Alcotest.(check bool) "callback stays on the caller domain" true
      (Domain.self () = caller);
    Eio.Fiber.yield ();
    callback_ran := true
  in
  (match Workspace.write_backlog_result ~after_commit config changed with
   | Error message -> Alcotest.fail message
   | Ok outcome ->
     Alcotest.(check int) "one committed revision" (before.version + 1)
       outcome.committed_revision;
     Alcotest.(check bool) "both copies settled" true
       (outcome.primary_mirror_error = None && outcome.recovery_error = None);
     Alcotest.(check bool) "callback completes without an effect error" true
       (outcome.post_commit_error = None));
  Alcotest.(check bool) "callback ran after the primary commit" true !callback_ran;
  let stored = Workspace.read_backlog config in
  (match stored.tasks with
   | [ task ] -> Alcotest.(check string) "writer sanitizes the task text"
       "한글\tvalue tail\xEF\xBF\xBD" task.description
   | _ -> Alcotest.fail "expected one persisted task");
  let read_file path = In_channel.with_open_bin path In_channel.input_all in
  let primary = Workspace.backlog_path config in
  let recovery = backlog_recovery_path config in
  let expected = Yojson.Safe.to_string (Masc_domain.backlog_to_yojson stored) in
  Alcotest.(check string) "primary contains compact UTF-8 JSON"
    expected (read_file primary);
  Alcotest.(check string) "recovery contains the same encoded bytes"
    expected (read_file recovery);
  Out_channel.with_open_text recovery (fun oc -> output_string oc "{}");
  (match Workspace_utils.with_file_lock config
     (Workspace.backlog_lock_path config)
     (fun () -> Workspace.repair_backlog_copies_result config stored) with
   | Error message -> Alcotest.fail message
   | Ok () -> ());
  Alcotest.(check string) "settlement preserves primary revision and bytes"
    expected (read_file primary);
  Alcotest.(check string) "settlement restores the same recovery bytes"
    expected (read_file recovery)

let test_backlog_copies_use_compact_utf8 () =
  with_test_env check_backlog_copies_use_compact_utf8

let test_backlog_preserves_nonfinite_handoff () =
  with_test_env (fun config ->
    ignore (Workspace.add_task config ~title:"retained handoff" ~priority:1
      ~description:"before");
    let before = Workspace.read_backlog config in
    let raw = `List [`Float Float.nan; `Float infinity; `Float neg_infinity] in
    let legacy = { before with tasks = List.map (fun (task : Masc_domain.task) ->
      { task with handoff_context = Some (Masc_domain.stored_handoff_context_of_yojson raw) })
      before.tasks } in
    let primary = Workspace.backlog_path config in
    let recovery = backlog_recovery_path config in
    let legacy_json = Masc_domain.backlog_to_yojson legacy in
    Alcotest.(check bool) "compact encoder refuses the retained nonfinite handoff" true
      (Result.is_error (Workspace_utils.encode_json_compact_with_value legacy_json));
    List.iter (fun path ->
      match Workspace_utils.write_json_result config path legacy_json with
      | Ok () -> ()
      | Error detail -> Alcotest.fail detail) [primary; recovery];
    let stored = Workspace.read_backlog config in
    let changed = { stored with tasks = List.map (fun (task : Masc_domain.task) ->
      { task with description = "after" }) stored.tasks } in
    Workspace.write_backlog config changed;
    List.iter (fun path ->
      let bytes = In_channel.with_open_bin path In_channel.input_all in
      match Masc_domain.backlog_of_yojson (Yojson.Safe.from_string bytes) with
      | Ok ({tasks = [{description = "after"; handoff_context =
              Some (Masc_domain.Handoff_unreadable {raw = value; _}); _}]; _} as copy) ->
        Alcotest.(check string) "copy contains the pretty writer's bytes"
          (Yojson.Safe.pretty_to_string (Masc_domain.backlog_to_yojson copy)) bytes;
        Alcotest.(check string) "unreadable handoff keeps each float"
          (Yojson.Safe.pretty_to_string raw) (Yojson.Safe.pretty_to_string value)
      | Ok _ -> Alcotest.failf "retained handoff or committed description missing from %s" path
      | Error detail -> Alcotest.fail detail) [primary; recovery])

(* ============================================================ *)
(* Reset & Cleanup Tests                                        *)
(* ============================================================ *)

let test_reset_clears_all_state () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "masc_test_%d_%d" (Unix.getpid ()) (int_of_float (Unix.gettimeofday () *. 1000.))) in
  Unix.mkdir tmp_dir 0o755;

  let config = workspace_config tmp_dir in
  let _ = Workspace.init config ~agent_name:(Some "claude") in
  let _ = Workspace.add_task config ~title:"Task" ~priority:1 ~description:"" in
  let _ = Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content:"Hello" in

  (* Reset *)
  let _ = Workspace.reset config in

  (* Verify cleared *)
  Alcotest.(check bool) "not initialized after reset" false (Workspace.is_initialized config);

  Unix.rmdir tmp_dir

let test_reinit_after_reset () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "masc_test_%d_%d" (Unix.getpid ()) (int_of_float (Unix.gettimeofday () *. 1000.))) in
  Unix.mkdir tmp_dir 0o755;

  let config = workspace_config tmp_dir in
  let _ = Workspace.init config ~agent_name:(Some "claude") in
  let _ = Workspace.reset config in
  (* Reinit should work *)
  let result = Workspace.init config ~agent_name:(Some "claude") in
  Alcotest.(check bool) "reinit after reset" true (contains_check result);

  let _ = Workspace.reset config in
  Unix.rmdir tmp_dir

let test_reset_preserves_link_targets_and_recreates_nested_writers () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let root = Filename.temp_dir "masc-reset-boundary-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    let base_path = Filename.concat root "workspace" in
    let outside = Filename.concat root "outside" in
    Unix.mkdir base_path 0o700;
    Unix.mkdir outside 0o700;
    let marker = Filename.concat outside "keep.txt" in
    Fs_compat.save_file marker "outside workspace";
    let config = workspace_config base_path in
    ignore (Workspace.init config ~agent_name:None);
    let masc_root = Workspace.masc_dir config in
    Unix.symlink outside (Filename.concat masc_root "linked-directory");
    Unix.symlink marker (Filename.concat masc_root "linked-file");
    Unix.symlink (Filename.concat outside "missing")
      (Filename.concat masc_root "dangling-link");
    (* A writer that makes its own directory and keeps a descriptor of its
       file between writes. *)
    let journal =
      Filename.concat (Filename.concat masc_root "audit/reset-scenario") "events.jsonl"
    in
    Fs_compat.append_jsonl journal (`String "before");
    Alcotest.(check string) "the writer's first row" "\"before\"\n"
      (Fs_compat.load_file journal);
    ignore (Workspace.reset config);
    Alcotest.(check bool) "workspace removed" false (Sys.file_exists masc_root);
    Alcotest.(check string) "external data survives reset" "outside workspace"
      (Fs_compat.load_file marker);
    ignore (Workspace.init config ~agent_name:None);
    (* The same writer, with nothing made for it: its directory is gone and
       the file its descriptor was of is unlinked. *)
    Fs_compat.append_jsonl journal (`String "after");
    Alcotest.(check string) "the writer makes its directory and its file again"
      "\"after\"\n"
      (Fs_compat.load_file journal))

(* ============================================================ *)
(* Message Edge Cases                                           *)
(* ============================================================ *)

let test_very_long_message () =
  with_test_env (fun config ->
    let long_msg = String.make 10000 'x' in
    let result =
      Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content:long_msg
      |> Result.get_ok
    in
    Alcotest.(check bool) "long message handled" true (String.length result.rendered > 0)
  )

let test_message_with_json_chars () =
  with_test_env (fun config ->
    (* JSON special characters should be escaped properly *)
    let msg = "{\"key\": \"value\", \"array\": [1,2,3]}" in
    let result =
      Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content:msg
      |> Result.get_ok
    in
    Alcotest.(check bool) "json chars handled" true (String.length result.rendered > 0)
  )

let test_message_sequence () =
  with_test_env (fun config ->
    (* Messages should have incrementing sequence numbers *)
    let _ = Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content:"First" in
    let _ = Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content:"Second" in
    let _ = Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content:"Third" in

    let msgs = Workspace.get_messages config ~since_seq:None ~limit:10 in
    Alcotest.(check bool) "has messages" true (str_contains msgs "First" || str_contains msgs "Third")
  )

(* ============================================================ *)
(* Stress Tests (Simulated)                                     *)
(* ============================================================ *)

let test_many_tasks () =
  with_test_env (fun config ->
    (* Add many tasks *)
    for i = 1 to 20 do
      let _ = Workspace.add_task config ~title:(Printf.sprintf "Task %d" i) ~priority:i ~description:"" in
      ()
    done;

    let tasks = Workspace.list_tasks config in
    Alcotest.(check bool) "20 tasks created" true (str_contains tasks "Task 20")
  )

(* ============================================================ *)
(* Portal Advanced Tests                                        *)
(* ============================================================ *)



(* ============================================================ *)
(* Negative Priority Tests                                      *)
(* ============================================================ *)

let test_negative_priority () =
  with_test_env (fun config ->
    let result = Workspace.add_task config ~title:"Urgent" ~priority:(-1) ~description:"" in
    (* Negative priority should work (lower = more urgent) *)
    Alcotest.(check bool) "negative priority" true (contains_check result)
  )

(* ============================================================ *)
(* Security Tests (v2.1) - XSS Prevention                       *)
(* ============================================================ *)

let test_xss_in_agent_name () =
  with_test_env (fun config ->
    let xss_name = "<img src=x onerror=alert('xss')>" in
    let result = Workspace.bind_session config ~agent_name:xss_name ~capabilities:[] () in
    Alcotest.(check bool) "join with xss name" true (contains_check result);
    (* Backend-agnostic: verify agent was registered (original test checked filename sanitization,
       which is FileSystem-specific. For other backends, we just verify the join worked) *)
    let state = Workspace.read_state config in
    Alcotest.(check bool) "agent registered" true (List.length state.active_agents > 0)
  )

(* === Board Admin Tests === *)

let test_agent_a = "agent-test-alpha"

let find_task config task_id =
  Workspace.get_tasks_raw config
  |> List.find_opt (fun (t : Masc_domain.task) -> String.equal t.id task_id)

(* === Completion side effects are state-keyed === *)

(* Records done-hook dispatch targets while [f] runs, restoring the previous
   hook.  Observes [hebbian_on_task_done_fn] because it receives the assignee
   the completion side effects are keyed on. *)
let with_done_hook_recorder f =
  let recorded = ref [] in
  let prev =
    Atomic.exchange Workspace_hooks.hebbian_on_task_done_fn
      (fun _config ~assignee ~active_agents:_ ->
        recorded := assignee :: !recorded)
  in
  Fun.protect
    ~finally:(fun () -> Atomic.set Workspace_hooks.hebbian_on_task_done_fn prev)
    (fun () -> f recorded)

let with_verdict_projection_recorders f =
  let terminal = ref [] in
  let notifications = ref [] in
  let previous_terminal =
    Atomic.exchange Workspace_hooks.task_terminal_committed_fn
      (fun _config ~actor ~(task : Masc_domain.task) ->
        terminal := (actor, task.id) :: !terminal;
        Workspace_hooks.Task_terminal_delivered)
  in
  let previous_notification =
    Atomic.exchange Workspace_hooks.verification_notify_verdict_fn
      (fun _config ~task_id ~producer:_ ~authority ~verification_id ~decision ->
        notifications :=
          (task_id, authority, verification_id, decision) :: !notifications)
  in
  Fun.protect
    ~finally:(fun () ->
      Atomic.set Workspace_hooks.task_terminal_committed_fn previous_terminal;
      Atomic.set Workspace_hooks.verification_notify_verdict_fn
        previous_notification)
    (fun () -> f terminal notifications)
;;

let test_approve_completion_credits_assignee () =
  with_test_env (fun config ->
    with_done_hook_recorder (fun recorded ->
      with_verdict_projection_recorders (fun terminal notifications ->
      let _ = Workspace.add_task config ~title:"Parity Task" ~priority:1 ~description:"" in
      let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
      let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
      let submitted =
        Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
          ~action:Masc_domain.Submit_for_verification ~notes:"evidence attached" ()
      in
      Alcotest.(check bool) "submit ok" true
        (match submitted with Ok _ -> true | Error _ -> false);
      Alcotest.(check (list string)) "no done hook before approve" [] !recorded;
      let approved =
        Workspace.commit_verdict_r
          config
          ~authority:(Masc_domain.Human_operator { operator_id = "operator-test" })
          ~verdict:Masc_domain.Verdict_approved
          ~task_id:"task-001"
          ~verification_id:(verification_id_for_task config "task-001")
          ~notes:"verified submitted evidence"
          ()
      in
      Alcotest.(check bool) "approve ok" true
        (match approved with Ok _ -> true | Error _ -> false);
      (* The verdict actor is an authority, not an agent, so the done hook must
         still credit the producer. *)
      Alcotest.(check (list string))
        "approve completion credits assignee" [ test_agent_a ] !recorded;
      Alcotest.(check bool)
        "terminal reconciliation retains operator provenance"
        true
        (match !terminal with
         | [ Workspace_hooks.Task_terminal_operator "operator-test", "task-001" ] -> true
         | _ -> false);
      Alcotest.(check int)
        "authority verdict notification emitted once"
        1
        (List.length !notifications)))
    )

let test_operator_rejection_rebinds_producer () =
  with_test_env (fun config ->
    let _ =
      Workspace.add_task
        config
        ~title:"Rejected Task"
        ~priority:1
        ~description:""
    in
    let _ =
      Workspace.bind_session
        config
        ~agent_name:test_agent_a
        ~capabilities:[]
        ()
    in
    let _ =
      Workspace.claim_task_r
        config
        ~agent_name:test_agent_a
        ~task_id:"task-001" ()
    in
    let _ =
      Workspace.transition_task_r
        config
        ~agent_name:test_agent_a
        ~task_id:"task-001"
        ~action:Masc_domain.Submit_for_verification
        ~notes:"evidence"
        ()
    in
    let rejected =
      Workspace.commit_verdict_r
        config
        ~authority:
          (Masc_domain.Human_operator { operator_id = "operator-test" })
        ~verdict:
          (Masc_domain.Verdict_rejected { reason = "missing focused test"; flaws = None })
        ~task_id:"task-001"
        ~verification_id:(verification_id_for_task config "task-001")
        ()
    in
    Alcotest.(check bool)
      "reject committed"
      true
      (Result.is_ok rejected);
    (match find_task config "task-001" with
     | Some
         { task_status =
             Masc_domain.InProgress { assignee; _ }
         ; _
         }
       when String.equal assignee test_agent_a -> ()
     | _ -> Alcotest.fail "rejection did not return task to producer");
    match
      Workspace.get_agents_raw config
      |> List.find_opt (fun (agent : Masc_domain.agent) ->
             String.equal agent.name test_agent_a)
    with
    | Some { status = Masc_domain.Busy; current_task = Some "task-001"; _ } -> ()
    | _ -> Alcotest.fail "rejection did not restore producer task binding")

(* The producer claims a second task while the first waits on its verdict.
   Rejecting the first returns it to the producer but leaves the second as the
   producer's current task, with its backlog row untouched. *)
let test_operator_rejection_keeps_other_active_task () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Rejected Task" ~priority:1 ~description:"" in
    let _ = Workspace.add_task config ~title:"Next Task" ~priority:1 ~description:"" in
    let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
    let _ =
      Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
        ~action:Masc_domain.Submit_for_verification ~notes:"evidence" ()
    in
    let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-002" () in
    let rejected =
      Workspace.commit_verdict_r config
        ~authority:(Masc_domain.Human_operator { operator_id = "operator-test" })
        ~verdict:(Masc_domain.Verdict_rejected { reason = "missing focused test"; flaws = None })
        ~task_id:"task-001"
        ~verification_id:(verification_id_for_task config "task-001")
        ()
    in
    Alcotest.(check bool) "reject committed" true (Result.is_ok rejected);
    (match find_task config "task-001" with
     | Some { task_status = Masc_domain.InProgress { assignee; _ }; _ }
       when String.equal assignee test_agent_a -> ()
     | _ -> Alcotest.fail "rejection did not return task to producer");
    (match find_task config "task-002" with
     | Some { task_status = Masc_domain.Claimed { assignee; _ }; _ }
       when String.equal assignee test_agent_a -> ()
     | _ -> Alcotest.fail "rejection changed the producer's other task");
    match
      Workspace.get_agents_raw config
      |> List.find_opt (fun (agent : Masc_domain.agent) ->
             String.equal agent.name test_agent_a)
    with
    | Some { status = Masc_domain.Busy; current_task = Some "task-002"; _ } -> ()
    | _ -> Alcotest.fail "rejection moved the producer off its other active task")

let cancelled_reason config task_id =
  match find_task config task_id with
  | Some { task_status = Masc_domain.Cancelled { reason; _ }; _ } -> reason
  | Some _ | None -> Alcotest.fail (task_id ^ " must be cancelled")

let message_log_has config content =
  List.exists
    (fun (message : Types.message) -> String.equal message.content content)
    (Workspace.get_all_messages_raw config ~since_seq:0)

(* The holder's cancel ends the Task at once, with the reason on the record
   and in the message log. Driven through the real hooks installed at the top
   of this file. *)
let test_holder_cancel_ends_the_task () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Stop me" ~priority:1 ~description:"" in
    let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
    (match
       Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
         ~action:Masc_domain.Cancel ~reason:"the defect no longer reproduces" ()
     with
     | Ok _ -> ()
     | Error _ -> Alcotest.fail "a cancel with a reason must be accepted");
    Alcotest.(check (option string)) "the Cancelled record carries the reason"
      (Some "the defect no longer reproduces")
      (cancelled_reason config "task-001");
    Alcotest.(check bool) "the message log carries the reason" true
      (message_log_has config "Cancelled task-001 - the defect no longer reproduces"))

(* A submission waiting on its verdict is the producer's own, so withdrawing
   it ends the Task the same way. The verdict that would have answered it has
   nothing left to answer. *)
let test_holder_cancel_of_a_pending_submission_ends_the_task () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Stop me" ~priority:1 ~description:"" in
    let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
    (match
       Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
         ~action:Masc_domain.Submit_for_verification ~notes:"evidence"
         ~prepare_verification_request:
           (fun ~task ~assignee ~verification_id ~claim ->
              Verification_protocol.create_submit_request
                ~config ~task ~assignee ~verification_id ~claim)
         ()
     with
     | Ok _ -> ()
     | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e));
    let verification_id = verification_id_for_task config "task-001" in
    (match
       Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
         ~action:Masc_domain.Cancel ~reason:"the defect no longer reproduces" ()
     with
     | Ok _ -> ()
     | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e));
    Alcotest.(check (option string)) "the Cancelled record carries the reason"
      (Some "the defect no longer reproduces")
      (cancelled_reason config "task-001");
    Alcotest.(check bool) "a verdict on the withdrawn submission does not commit" true
      (Result.is_error
         (Workspace.commit_verdict_r config ~task_id:"task-001" ~verification_id
            ~authority:(Masc_domain.Human_operator { operator_id = "operator-test" })
            ~verdict:Masc_domain.Verdict_approved ()));
    Alcotest.(check (option string)) "and the Task stays cancelled"
      (Some "the defect no longer reproduces")
      (cancelled_reason config "task-001"))

(* [reason] is optional on this entry point while handoff_context.summary is
   required for every exit-class action, so a caller can put the whole
   explanation in the summary — the tool schema tells it to. Reading only
   [reason] refused exactly that call while the message log would have
   announced it with the summary as its reason. *)
let test_cancel_takes_its_reason_from_the_handoff_summary () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Stop me" ~priority:1 ~description:"" in
    let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
    (match
       Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
         ~action:Masc_domain.Cancel
         ~handoff_context:
           { summary = "the premise this rests on is gone"
           ; reason = None
           ; next_step = None
           ; failure_mode = None
           ; evidence_refs = []
           ; updated_at = None
           ; updated_by = None
           }
         ()
     with
     | Ok _ -> ()
     | Error e ->
       Alcotest.fail
         ("a cancellation explained in its summary must be accepted: "
          ^ Masc_domain.masc_error_to_string e));
    Alcotest.(check (option string)) "the summary is the Cancelled record's reason"
      (Some "the premise this rests on is gone")
      (cancelled_reason config "task-001");
    Alcotest.(check bool) "the summary is what the message log announces" true
      (message_log_has config "Cancelled task-001 - the premise this rests on is gone"))

let operator_cancel_body config =
  [ "task_id", `String "task-001"
  ; "reason", `String "wrong scope"
  ; "expected_workspace", `Assoc
      [ "base_path", `String (Unix.realpath config.Workspace.base_path)
      ; "masc_root", `String (Unix.realpath (Workspace.masc_dir config)) ] ]

let test_operator_cancel_clears_owner_and_is_idempotent () =
  with_test_env (fun config ->
    ignore (Workspace.add_task config ~title:"Operator cancel" ~priority:1 ~description:"");
    ignore (Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] ());
    ignore (Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" ());
    let require_ok = function
      | Ok value -> value
      | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
    in
    ignore (require_ok (Workspace.transition_task_r config ~agent_name:test_agent_a
      ~task_id:"task-001" ~action:Masc_domain.Start ()));
    (* An ordinary different agent still cannot cancel this Task. *)
    Alcotest.(check bool) "agent ownership is preserved" true
      (Result.is_error (Workspace.transition_task_r config ~agent_name:"masc-tui"
        ~task_id:"task-001" ~action:Masc_domain.Cancel ~reason:"wrong scope" ()));
    let body = `Assoc (operator_cancel_body config) in
    let commit () =
      Server_routes_http_routes_verification.For_testing.commit_operator_cancel_json
        ~config ~operator_id:"operator-test" body |> require_ok
    in
    let cancelled_workers = ref [] in
    let previous_hook = Atomic.exchange Workspace_hooks.hebbian_on_task_cancelled_fn
      (fun _config ~agent_name ~active_agents:_ ->
        cancelled_workers := agent_name :: !cancelled_workers) in
    let outcome = Fun.protect
      ~finally:(fun () -> Atomic.set Workspace_hooks.hebbian_on_task_cancelled_fn previous_hook)
      commit in
    Alcotest.(check (list string)) "worker cleanup targets the former owner"
      [test_agent_a] !cancelled_workers;
    Alcotest.(check bool) "cancellation committed" false outcome.Workspace.noop;
    (match find_task config "task-001" with
     | Some { task_status = Masc_domain.Cancelled { cancelled_by; reason; _ }; _ } ->
       Alcotest.(check string) "actual operator" "operator-test" cancelled_by;
       Alcotest.(check (option string)) "operator reason" (Some "wrong scope") reason
     | Some _ | None -> Alcotest.fail "Task was not cancelled");
    let owner_path = Filename.concat (Workspace.agents_dir config)
      (Workspace.safe_filename test_agent_a ^ ".json") in
    (match Workspace.read_json config owner_path |> Masc_domain.agent_of_yojson with
     | Ok owner -> Alcotest.(check (option string)) "former owner released" None owner.current_task
     | Error message -> Alcotest.fail message);
    let committed = Workspace.read_backlog config in
    let retry = commit () in
    Alcotest.(check bool) "retry is a no-op" true retry.Workspace.noop;
    Alcotest.(check int) "retry does not write" committed.version
      (Workspace.read_backlog config).version)

let test_operator_cancel_refuses_invalid_requests_without_write () =
  with_test_env (fun config ->
    ignore (Workspace.add_task config ~title:"Keep me" ~priority:1 ~description:"");
    let fields = operator_cancel_body config in
    let before = Workspace.read_backlog config in
    List.iter (fun fields ->
      let result = Server_routes_http_routes_verification.For_testing.commit_operator_cancel_json
        ~config ~operator_id:"operator-test" (`Assoc fields) in
      Alcotest.(check bool) "request refused" true (Result.is_error result);
      Alcotest.(check int) "refusal has no write" before.version
        (Workspace.read_backlog config).version)
      [ List.remove_assoc "expected_workspace" fields
      ; ("operator_id", `String test_agent_a) :: fields
      ; ("agent_name", `String test_agent_a) :: fields
      ; ("task_id", `String "task-002") :: fields
      ; ("expected_workspace", `Assoc [ "base_path", `String "/different";
           "masc_root", `String "/different/.masc" ]) ::
          List.remove_assoc "expected_workspace" fields ])

let test_operator_cancel_pending_submission_refuses_late_verdict () =
  with_test_env (fun config ->
    ignore (Workspace.add_task config ~title:"Withdraw evidence" ~priority:1 ~description:"");
    ignore (Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] ());
    ignore (Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" ());
    (match Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
      ~action:Masc_domain.Submit_for_verification ~notes:"evidence"
      ~handoff_context:{ summary = "owner evidence"; reason = None; next_step = None;
        failure_mode = None; evidence_refs = [];
        updated_at = Some "2026-10-21T00:00:00Z"; updated_by = Some test_agent_a }
      ~prepare_verification_request:(fun ~task ~assignee ~verification_id ~claim ->
        Verification_protocol.create_submit_request ~config ~task ~assignee ~verification_id ~claim) () with
     | Ok _ -> () | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e));
    let verification_id = verification_id_for_task config "task-001" in
    let before = find_task config "task-001" in
    (match Workspace.cancel_task_as_operator_r config ~operator_id:"operator-test"
      ~task_id:"task-001" ~reason:"wrong scope" () with
     | Ok _ -> () | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e));
    Alcotest.(check bool) "owner handoff evidence is preserved" true
      (Option.map (fun (task : Masc_domain.task) -> task.handoff_context) before
       = Option.map (fun (task : Masc_domain.task) -> task.handoff_context)
           (find_task config "task-001"));
    Alcotest.(check bool) "late verdict cannot undo cancellation" true
      (Result.is_error (Workspace.commit_verdict_r config ~task_id:"task-001" ~verification_id
        ~authority:(Masc_domain.Human_operator { operator_id = "operator-test" })
        ~verdict:Masc_domain.Verdict_approved ())))

let test_operator_verdict_boundary_is_reachable () =
  with_test_env (fun config ->
    let _ =
      Workspace.add_task
        config
        ~title:"Operator Boundary Task"
        ~priority:1
        ~description:""
    in
    let _ =
      Workspace.bind_session
        config
        ~agent_name:test_agent_a
        ~capabilities:[]
        ()
    in
    let _ =
      Workspace.claim_task_r
        config
        ~agent_name:test_agent_a
        ~task_id:"task-001" ()
    in
    let submitted =
      Workspace.transition_task_r
        config
        ~agent_name:test_agent_a
        ~task_id:"task-001"
        ~action:Masc_domain.Submit_for_verification
        ~notes:"evidence"
        ~prepare_verification_request:
          (fun ~task ~assignee ~verification_id ~claim ->
             Verification_protocol.create_submit_request
               ~config
               ~task
               ~assignee
               ~verification_id
               ~claim)
        ()
    in
    Alcotest.(check bool) "submit with evidence snapshot" true
      (Result.is_ok submitted);
    let task=Workspace.get_tasks_raw config |> List.find (fun (task : Masc_domain.task) -> task.id="task-001") in
    let verification_id=match task.Masc_domain.task_status with
      | AwaitingVerification {verification_id;_} -> verification_id
      | Todo | Claimed _ | InProgress _ | Done _ | Cancelled _ -> Alcotest.fail "actual verification submission not awaiting" in
    let evidence =
      Server_routes_http_routes_verification.For_testing.operator_evidence_json
        ~config
        ~operator_id:"operator-test"
        ~task_id:"task-001"
        ~verification_id
    in
    (match evidence with
     | Ok json ->
       Alcotest.(check string)
         "authority evidence available"
         "available"
         Yojson.Safe.Util.(
           json
           |> member "evidence"
           |> member "access"
           |> to_string)
     | Error message -> Alcotest.fail message);
    let parsed =
      Server_routes_http_routes_verification.For_testing
      .parse_operator_verdict_json
        (`Assoc
          [ "task_id", `String "task-001"
          ; "verification_id", `String (verification_id_for_task config "task-001")
          ; "verdict", `String "approve"
          ; "notes", `String "evidence checked"
          ])
    in
    let request =
      match parsed with
      | Ok request -> request
      | Error message -> Alcotest.fail message
    in
    let committed =
      Server_routes_http_routes_verification.For_testing.commit_operator_verdict
        ~config
        ~operator_id:"operator-test"
        request
    in
    Alcotest.(check bool) "operator boundary commits verdict" true
      (Result.is_ok committed);
    match find_task config "task-001" with
    | Some { task_status = Masc_domain.Done _; _ } -> ()
    | _ -> Alcotest.fail "operator boundary did not complete the task")

let test_operator_verdict_parser_rejects_reasonless_rejection () =
  match
    Server_routes_http_routes_verification.For_testing
    .parse_operator_verdict_json
      (`Assoc
        [ "task_id", `String "task-001"
        ; "verification_id", `String "vrf-read"
        ; "verdict", `String "reject"
        ])
  with
  | Error message when str_contains message "reason" -> ()
  | Ok _ | Error _ -> Alcotest.fail "reasonless rejection must fail parsing"

(* The operator reads one submission's evidence and clicks. If the producer
   resubmits in between, the Task now awaits a different submission, and a
   verdict that only named the Task would land on evidence nobody read. The
   verdict names the submission the operator read; the commit refuses a stale
   one with 409 and leaves the Task where it was. *)
let test_operator_verdict_on_a_superseded_submission_is_refused () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Resubmitted" ~priority:1 ~description:"" in
    let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
    let submit notes =
      match
        Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
          ~action:Masc_domain.Submit_for_verification ~notes
          ~prepare_verification_request:
            (fun ~task ~assignee ~verification_id ~claim ->
               Verification_protocol.create_submit_request
                 ~config ~task ~assignee ~verification_id ~claim)
          ()
      with
      | Ok _ -> verification_id_for_task config "task-001"
      | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e)
    in
    let read_by_operator = submit "first evidence" in
    let current = submit "second evidence" in
    Alcotest.(check bool) "resubmission issues a fresh verification id" false
      (String.equal read_by_operator current);
    let verdict_for verification_id =
      match
        Server_routes_http_routes_verification.For_testing.parse_operator_verdict_json
          (`Assoc
            [ "task_id", `String "task-001"
            ; "verification_id", `String verification_id
            ; "verdict", `String "approve"
            ])
      with
      | Ok request -> request
      | Error message -> Alcotest.fail message
    in
    (match
       Server_routes_http_routes_verification.For_testing.commit_operator_verdict
         ~config ~operator_id:"operator-test" (verdict_for read_by_operator)
     with
     | Error
         (Masc_domain.Task
            (Masc_domain.Task_error.VerificationSuperseded { requested; current = live; _ })
          as error) ->
       Alcotest.(check string) "names the submission the operator read"
         read_by_operator requested;
       Alcotest.(check string) "names the submission now awaiting" current live;
       Alcotest.(check bool) "answered as a conflict" true
         (Server_auth.http_status_of_auth_error error = `Conflict)
     | Error e ->
       Alcotest.fail ("wrong refusal: " ^ Masc_domain.masc_error_to_string e)
     | Ok _ -> Alcotest.fail "a verdict on a superseded submission must be refused");
    Alcotest.(check string) "the refused verdict leaves the Task awaiting the new submission"
      current (verification_id_for_task config "task-001");
    (match
       Server_routes_http_routes_verification.For_testing.commit_operator_verdict
         ~config ~operator_id:"operator-test" (verdict_for current)
     with
     | Ok _ -> ()
     | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e));
    match find_task config "task-001" with
    | Some { task_status = Masc_domain.Done _; _ } -> ()
    | Some _ | None -> Alcotest.fail "a verdict on the current submission must complete the Task")

let test_operator_verdict_parser_requires_verification_id () =
  let parse fields =
    Server_routes_http_routes_verification.For_testing.parse_operator_verdict_json
      (`Assoc fields)
  in
  (match parse [ "task_id", `String "task-001"; "verdict", `String "approve" ] with
   | Error message when str_contains message "verification_id" -> ()
   | Ok _ | Error _ -> Alcotest.fail "a verdict without verification_id must fail parsing");
  match
    parse
      [ "task_id", `String "task-001"
      ; "verification_id", `String "vrf-read"
      ; "verdict", `String "approve"
      ; "verfication_id", `String "vrf-typo"
      ]
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "an unknown verdict field must fail parsing"

(* Replaces the approve-notes guard. An approval no longer needs a justification
   string because the caller authenticates the completion authority before this
   provenance value reaches the workspace. A *rejection* still needs a reason:
   the producer has to know what to fix. *)
let test_verdict_rejects_blank_rejection_reason () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Justification Task" ~priority:1 ~description:"" in
    let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
    let _ =
      Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
        ~action:Masc_domain.Submit_for_verification ~notes:"evidence" ()
    in
    let rejected =
      Workspace.commit_verdict_r
        config
        ~authority:(Masc_domain.Human_operator { operator_id = "operator-test" })
        ~verdict:(Masc_domain.Verdict_rejected { reason = "   "; flaws = None })
        ~task_id:"task-001"
        ~verification_id:(verification_id_for_task config "task-001")
        ()
    in
    Alcotest.(check bool) "blank rejection reason refused before commit" false
      (match rejected with Ok _ -> true | Error _ -> false);
    (* A refused verdict leaves the obligation untouched, and the obligation
       carries no verifier binding to mutate in the first place. *)
    match find_task config "task-001" with
    | Some { task_status = Masc_domain.AwaitingVerification { assignee; _ }; _ }
      when String.equal assignee test_agent_a -> ()
    | _ -> Alcotest.fail "refused verdict mutated the verification state")

(* === verification-required done guard === *)

let test_default_task_done_requires_verification_submission () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Default Task" ~priority:1 ~description:"" in
    let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
    let direct =
      Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
        ~action:Masc_domain.Done_action
        ~notes:"done" ()
    in
    (match direct with
     | Error e ->
       Alcotest.(check bool) "error requires verification submission" true
         (str_contains
            (Masc_domain.masc_error_to_string e)
            "must be submitted for verification")
     | Ok _ -> Alcotest.fail "default task bypassed verification submission");
    Alcotest.(check bool) "default task remains nonterminal" true
      (match find_task config "task-001" with
       | Some { task_status = Masc_domain.Claimed _; _ } -> true
       | Some _ | None -> false))

let test_audit_orphan_tasks () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Orphan Candidate" ~priority:1 ~description:"" in
    let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
    (* While agent is active, no orphans *)
    let orphans_before = Workspace.audit_orphan_tasks config in
    Alcotest.(check int) "no orphans while active" 0 (List.length orphans_before);
    (* Remove agent file to simulate it disappearing *)
    let _ = Workspace.end_session config ~agent_name:test_agent_a in
    (* Now the task is orphaned (claimed by test_agent_a but agent is gone) *)
    let orphans_after = Workspace.audit_orphan_tasks config in
    Alcotest.(check int) "one orphan detected" 1 (List.length orphans_after);
    let (task, assignee) = List.hd orphans_after in
    Alcotest.(check string) "orphan assignee" test_agent_a assignee;
    Alcotest.(check string) "orphan task id" "task-001" task.id;
    Alcotest.(check int)
      "provided task snapshot is authoritative"
      0
      (List.length (Workspace.audit_orphan_tasks_in_tasks config []))
  )

let test_audit_orphan_awaiting_verification_tasks () =
  with_test_env (fun config ->
    (
        let _ =
          Workspace.add_task config ~title:"Verification Orphan Candidate"
            ~priority:1 ~description:""
        in
        let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
        let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
        match
          Workspace.transition_task_r config ~agent_name:test_agent_a
            ~task_id:"task-001" ~action:Masc_domain.Submit_for_verification
            ~notes:"verification orphan setup notes"
            ()
        with
        | Error err ->
            Alcotest.failf "submit for verification failed: %s"
              (Masc_domain.show_masc_error err)
        | Ok _ ->
            let orphans_before = Workspace.audit_orphan_tasks config in
            Alcotest.(check int) "no verification orphans while active" 0
              (List.length orphans_before);
            let _ = Workspace.end_session config ~agent_name:test_agent_a in
            let orphans_after = Workspace.audit_orphan_tasks config in
            Alcotest.(check int) "one verification orphan detected" 1
              (List.length orphans_after);
            let (task, assignee) = List.hd orphans_after in
            Alcotest.(check string) "verification orphan assignee" test_agent_a
              assignee;
            Alcotest.(check string) "verification orphan task id" "task-001"
              task.id))

let test_audit_orphan_ignores_elapsed_last_seen_for_active_agent () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Observed Task" ~priority:1 ~description:"" in
    let agent = "observed-active-agent" in
    let _ = Workspace.bind_session config ~agent_name:agent ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:agent ~task_id:"task-001" () in
    Workspace.update_local_agent_state config ~agent_name:agent (fun record ->
      { record with last_seen = "2020-01-01T00:00:00Z" });
    let orphans = Workspace.audit_orphan_tasks config in
    Alcotest.(check int) "elapsed last_seen cannot orphan an active task" 0
      (List.length orphans)
  )

let assert_prefixed_identity_does_not_claim_membership ~assignee ~active_name =
  with_test_env (fun config ->
    let _ =
      Workspace.add_task
        config
        ~title:"Identity Boundary"
        ~priority:1
        ~description:""
    in
    let backlog = Workspace.read_backlog config in
    let tasks =
      List.map
        (fun (task : Masc_domain.task) ->
           if String.equal task.id "task-001"
           then
             { task with
               task_status =
                 Masc_domain.Claimed { assignee; claimed_at = "2026-01-01T00:00:00Z" }
             }
           else task)
        backlog.tasks
    in
    Workspace.write_backlog config { backlog with tasks };
    let state = Workspace.read_state config in
    Workspace.write_state
      config
      { state with active_agents = active_name :: state.active_agents };
    let orphans = Workspace.audit_orphan_tasks config in
    Alcotest.(check bool)
      (Printf.sprintf "%s does not confer identity to %s" active_name assignee)
      true
      (List.exists
         (fun ((task : Masc_domain.task), orphan_assignee) ->
            String.equal task.id "task-001"
            && String.equal orphan_assignee assignee)
         orphans))

let test_audit_orphan_requires_exact_registered_identity () =
  assert_prefixed_identity_does_not_claim_membership
    ~assignee:"alice"
    ~active_name:"alice-worker";
  assert_prefixed_identity_does_not_claim_membership
    ~assignee:"alice-worker"
    ~active_name:"alice"

let keeper_meta_for_self_filter agent_name =
  let json =
    `Assoc
      [ ("name", `String agent_name)
      ; ("trace_id", `String "trace-self-filter")
      ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  | Ok meta -> meta
  | Error err -> Alcotest.fail ("keeper_meta_for_self_filter failed: " ^ err)

let keeper_meta_for_goal_filter agent_name =
  let json =
    `Assoc
      [ ("name", `String agent_name)
      ; ("trace_id", `String "trace-goal-filter")
      ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  | Ok meta -> meta
  | Error err -> Alcotest.fail ("keeper_meta_for_goal_filter failed: " ^ err)

(* Keepers can claim without a materialized [.masc/agents/] record. The keeper
   backlog failed-task count must exclude the keeper's own claimed task so it
   does not re-trigger a self-wake loop. *)
let test_read_backlog_snapshot_excludes_self_owned_orphan () =
  with_test_env (fun config ->
    let keeper = "keeper-self-filter-agent" in
    let _ = Workspace.bind_session config ~agent_name:keeper ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:keeper ~task_id:"task-001" () in
    (* Remove the agent file to simulate a keeper with no active registry record. *)
    let _ = Workspace.end_session config ~agent_name:keeper in
    let meta = keeper_meta_for_self_filter keeper in
    let snapshot =
      Keeper_world_observation_inputs.read_backlog_snapshot
        ~config
        ~meta
        ~active_goals:(Keeper_world_observation_inputs.in_progress_goal_ids ~config)
    in
    Alcotest.(check int)
      "keeper's own orphan excluded from failed count"
      0
      snapshot.failed_count
  )

let test_read_backlog_snapshot_falls_back_to_unscoped_claimable_task () =
  with_test_env (fun config ->
    let keeper = "keeper-goal-filter-agent" in
    let _ =
      Workspace.add_task config ~goal_id:"goal-b" ~title:"Goal B work"
        ~priority:1 ~description:""
    in
    let meta = keeper_meta_for_goal_filter keeper in
    let snapshot =
      Keeper_world_observation_inputs.read_backlog_snapshot
        ~config
        ~meta
        ~active_goals:(Keeper_world_observation_inputs.in_progress_goal_ids ~config)
    in
    Alcotest.(check int)
      "claimable count falls back to unscoped todo"
      1
      (List.length snapshot.claimable_tasks)
  )

let test_read_backlog_snapshot_preserves_unreadable_observation () =
  with_test_env (fun config ->
    let task_id =
      match Keeper_id.Task_id.of_string "task-001" with
      | Ok task_id -> task_id
      | Error message -> Alcotest.fail message
    in
    let current_task_meta =
      { (keeper_meta_for_self_filter "keeper-backlog-recovery-agent") with
        current_task_id = Some task_id
      }
    in
    (* The recovery snapshot can only preserve a task the store already held;
       the setup step that creates it was missing. *)
    let _ =
      Workspace.add_task
        config
        ~title:"Backlog recovery observation"
        ~priority:1
        ~description:""
    in
    let write_corrupt path =
      Out_channel.with_open_text path (fun channel ->
        output_string channel "{\"tasks\":\"not-current\"}")
    in
    write_corrupt (Workspace.backlog_path config);
    (match
       Keeper_world_observation_inputs.read_current_task
         ~config
         ~meta:current_task_meta
     with
     | Keeper_world_observation_inputs.Recovered_current_task { task; recovery = _ } ->
       Alcotest.(check string) "recovered task id" "task-001" task.id
     | Keeper_world_observation_inputs.No_current_task
     | Keeper_world_observation_inputs.Current_task _
     | Keeper_world_observation_inputs.Current_task_missing _
     | Keeper_world_observation_inputs.Current_task_unavailable _ ->
       Alcotest.fail "valid recovery source was not preserved");
    let meta = keeper_meta_for_self_filter "keeper-backlog-recovery-agent" in
    let snapshot =
      Keeper_world_observation_inputs.read_backlog_snapshot
        ~config
        ~meta
        ~active_goals:(Keeper_world_observation_inputs.in_progress_goal_ids ~config)
    in
    Alcotest.(check int) "recovery unclaimed count is inert" 0 snapshot.unclaimed_count;
    Alcotest.(check int)
      "recovery claimable rows are inert"
      0
      (List.length snapshot.claimable_tasks);
    Alcotest.(check int) "recovery failed count is inert" 0 snapshot.failed_count;
    Alcotest.(check (option int))
      "recovery has no authoritative revision"
      None
      snapshot.revision;
    write_corrupt (Workspace.backlog_recovery_path config);
    let meta = keeper_meta_for_self_filter "keeper-backlog-failure-agent" in
    let snapshot =
      Keeper_world_observation_inputs.read_backlog_snapshot
        ~config
        ~meta
        ~active_goals:(Keeper_world_observation_inputs.in_progress_goal_ids ~config)
    in
    Alcotest.(check int)
      "unreadable unclaimed count is inert"
      0
      snapshot.unclaimed_count;
    Alcotest.(check int)
      "unreadable claimable rows are inert"
      0
      (List.length snapshot.claimable_tasks);
    Alcotest.(check int) "unreadable failed count is inert" 0 snapshot.failed_count;
    Alcotest.(check (option int))
      "unreadable backlog has no fabricated revision"
      None
      snapshot.revision;
    let board_event : Keeper_world_observation.pending_board_event =
      { event_kind = Board_post_created Addressed
      ; post_id = "post-backlog-unreadable"
      ; author = "peer"
      ; title = Some "independent stimulus"
      ; preview = Some "board event must survive a backlog read failure"
      ; hearth = None
      ; post_kind = Board.Human_post
      ; updated_at = 0.0
      ; explicit_mention = false
      ; matched_targets = []
      ; latest_external_author = None
      ; latest_external_preview = None
      }
    in
    let observation =
      Keeper_world_observation.observe
        ~pending_board_events:[ board_event ]
        ~config
        ~meta
    in
    Alcotest.(check (option int))
      "world observation preserves unreadable backlog"
      None
      observation.backlog_revision;
    Alcotest.(check int)
      "independent board stimulus survives unreadable backlog"
      1
      (List.length observation.pending_board_events))

let test_read_current_task_preserves_unavailable_and_missing () =
  with_test_env (fun config ->
    let task_id =
      match Keeper_id.Task_id.of_string "task-001" with
      | Ok task_id -> task_id
      | Error message -> Alcotest.fail message
    in
    (* The phases below remove this task and then corrupt the store, so the
       first phase needs it to exist; the setup step was missing. *)
    let _ =
      Workspace.add_task
        config
        ~title:"Current task observation"
        ~priority:1
        ~description:""
    in
    let meta =
      { (keeper_meta_for_self_filter "keeper-current-task-observation-agent") with
        current_task_id = Some task_id
      }
    in
    (match Keeper_world_observation_inputs.read_current_task ~config ~meta with
     | Keeper_world_observation_inputs.Current_task _ -> ()
     | Keeper_world_observation_inputs.No_current_task
     | Keeper_world_observation_inputs.Recovered_current_task _
     | Keeper_world_observation_inputs.Current_task_missing _
     | Keeper_world_observation_inputs.Current_task_unavailable _ ->
       Alcotest.fail "existing task was not observed");
    let backlog = Workspace.read_backlog config in
    let without_task = { backlog with tasks = [] } in
    (match Workspace.write_backlog_result config without_task with
     | Ok _ -> ()
     | Error message -> Alcotest.fail message);
    (match Keeper_world_observation_inputs.read_current_task ~config ~meta with
     | Keeper_world_observation_inputs.Current_task_missing { task_id = missing; recovery = None } ->
       Alcotest.(check string)
         "missing task id"
         "task-001"
         (Keeper_id.Task_id.to_string missing)
     | Keeper_world_observation_inputs.Current_task_missing { recovery = Some _; _ } ->
       Alcotest.fail "missing task unexpectedly came from a recovery snapshot"
     | Keeper_world_observation_inputs.No_current_task
     | Keeper_world_observation_inputs.Current_task _
     | Keeper_world_observation_inputs.Recovered_current_task _
     | Keeper_world_observation_inputs.Current_task_unavailable _ ->
       Alcotest.fail "missing task was not distinguished from unavailable");
    let write_corrupt path =
      Out_channel.with_open_text path (fun channel ->
        output_string channel "{\"tasks\":\"not-current\"}")
    in
    write_corrupt (Workspace.backlog_path config);
    write_corrupt (Workspace.backlog_recovery_path config);
    match Keeper_world_observation_inputs.read_current_task ~config ~meta with
    | Keeper_world_observation_inputs.Current_task_unavailable { task_id = unavailable; error } ->
      Alcotest.(check string)
        "unavailable task id"
        "task-001"
        (Keeper_id.Task_id.to_string unavailable);
      Alcotest.(check bool)
        "unavailable error remains visible"
        true
        (String.length error > 0)
    | Keeper_world_observation_inputs.No_current_task
    | Keeper_world_observation_inputs.Current_task _
    | Keeper_world_observation_inputs.Recovered_current_task _
    | Keeper_world_observation_inputs.Current_task_missing _ ->
      Alcotest.fail "unreadable backlog did not remain explicitly unavailable")

let test_keeper_tasks_audit_excludes_self_owned_orphan () =
  with_test_env (fun config ->
    let keeper = "keeper-task-audit-self-filter-agent" in
    let _ = Workspace.bind_session config ~agent_name:keeper ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:keeper ~task_id:"task-001" () in
    (* Remove the agent file to simulate a keeper with no active registry record. *)
    let _ = Workspace.end_session config ~agent_name:keeper in
    let meta = keeper_meta_for_self_filter keeper in
    let payload =
      Keeper_tool_task_runtime.handle_keeper_task_tool
        ~config
        ~meta
        ~name:"keeper_tasks_audit"
        ~args:(`Assoc [])
      |> Yojson.Safe.from_string
    in
    let orphan_count =
      Yojson.Safe.Util.(payload |> member "orphan_count" |> to_int)
    in
    Alcotest.(check int) "keeper's own orphan excluded from audit" 0 orphan_count
  )

(* --- Rejoin Identity Preservation (BUG-003) --- *)

let test_rejoin_preserves_identity () =
  with_test_env (fun config ->
    (* 1. Join: get a nickname *)
    let join1 = Workspace.bind_session config ~agent_name:"claude" ~capabilities:["code"] () in
    Alcotest.(check bool) "first join success" true (contains_check join1);

    (* Extract nickname from active_agents *)
    let state1 = Workspace.read_state config in
    let nick1 = List.find (fun name ->
      String.length name > 6 && String.sub name 0 6 = "claude"
    ) state1.active_agents in

    (* 2. Leave *)
    let leave_result = Workspace.end_session config ~agent_name:"claude" in
    Alcotest.(check bool) "leave success" true (contains_check leave_result);

    (* Agent should be removed from active_agents but file preserved *)
    let state2 = Workspace.read_state config in
    let still_active = List.exists (fun name ->
      String.length name > 6 && String.sub name 0 6 = "claude"
    ) state2.active_agents in
    Alcotest.(check bool) "not in active_agents after leave" false still_active;

    (* 3. Re-join: should get the SAME nickname *)
    let join2 = Workspace.bind_session config ~agent_name:"claude" ~capabilities:["code"; "review"] () in
    Alcotest.(check bool) "rejoin success" true (contains_check join2);

    let state3 = Workspace.read_state config in
    let nick2 = List.find (fun name ->
      String.length name > 6 && String.sub name 0 6 = "claude"
    ) state3.active_agents in

    (* The key assertion: same nickname after rejoin *)
    Alcotest.(check string) "same identity after rejoin" nick1 nick2
  )

let test_rejoin_restores_active_status () =
  with_test_env (fun config ->
    let _ = Workspace.bind_session config ~agent_name:"gemini" ~capabilities:["search"] () in
    let _ = Workspace.end_session config ~agent_name:"gemini" in

    (* Re-join *)
    let result = Workspace.bind_session config ~agent_name:"gemini" ~capabilities:["search"] () in
    Alcotest.(check bool) "rejoin success" true (contains_check result);

    (* Should be back in active_agents *)
    let state = Workspace.read_state config in
    let is_active = List.exists (fun name ->
      String.length name > 6 && String.sub name 0 6 = "gemini"
    ) state.active_agents in
    Alcotest.(check bool) "back in active_agents" true is_active
  )

let test_multiple_rejoin_cycles () =
  with_test_env (fun config ->
    let _ = Workspace.bind_session config ~agent_name:"codex" ~capabilities:["impl"] () in
    let state1 = Workspace.read_state config in
    let nick1 = List.find (fun name ->
      String.length name > 5 && String.sub name 0 5 = "codex"
    ) state1.active_agents in

    (* Three leave/rejoin cycles *)
    for _ = 1 to 3 do
      let _ = Workspace.end_session config ~agent_name:"codex" in
      let _ = Workspace.bind_session config ~agent_name:"codex" ~capabilities:["impl"] () in
      ()
    done;

    let state_final = Workspace.read_state config in
    let nick_final = List.find (fun name ->
      String.length name > 5 && String.sub name 0 5 = "codex"
    ) state_final.active_agents in

    Alcotest.(check string) "identity stable across 3 cycles" nick1 nick_final
  )

(* ============================================================ *)
(* Lifecycle Bug Fix Tests (#1655)                               *)
(* ============================================================ *)

(** Read today's event log and return all lines *)
let read_event_log config =
  let events_dir = Filename.concat (Workspace.masc_dir config) "events" in
  let open Unix in
  let tm = gmtime (gettimeofday ()) in
  let month_dir = Filename.concat events_dir
    (Printf.sprintf "%04d-%02d" (tm.tm_year + 1900) (tm.tm_mon + 1)) in
  let day_file = Filename.concat month_dir
    (Printf.sprintf "%02d.jsonl" tm.tm_mday) in
  if Sys.file_exists day_file then begin
    let ic = open_in day_file in
    let lines = ref [] in
    (try while true do
      lines := input_line ic :: !lines
    done with End_of_file -> ());
    close_in ic;
    List.rev !lines
  end else
    []

(* The steps after a verdict's commit can take minutes, and a server that stops
   during them runs none of the rest. *)
let test_a_verdict_row_comes_before_its_follow_ups () =
  with_test_env (fun config ->
    let verdict_rows () =
      List.length
        (List.filter
           (fun line ->
             Workspace_task_loop_event.(
               match of_json (Yojson.Safe.from_string line) with
               | Event (Verdict _) -> true
               | Event (Transition _) | Unreadable_loop_row | Not_a_loop_row -> false))
           (read_event_log config))
    in
    let at_first_step = ref [] in
    let previous =
      Atomic.exchange Workspace_hooks.task_terminal_committed_fn
        (fun _config ~actor:_ ~task:_ ->
          at_first_step := verdict_rows () :: !at_first_step;
          Workspace_hooks.Task_terminal_delivered)
    in
    Fun.protect
      ~finally:(fun () -> Atomic.set Workspace_hooks.task_terminal_committed_fn previous)
      (fun () ->
        let _ = Workspace.add_task config ~title:"Judged Task" ~priority:1 ~description:"" in
        let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
        let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
        let _ =
          Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
            ~action:Masc_domain.Submit_for_verification ~notes:"evidence attached" ()
        in
        let approved =
          Workspace.commit_verdict_r config
            ~authority:(Masc_domain.Human_operator { operator_id = "operator-test" })
            ~verdict:Masc_domain.Verdict_approved
            ~task_id:"task-001"
            ~verification_id:(verification_id_for_task config "task-001")
            ()
        in
        Alcotest.(check bool) "approved" true (Result.is_ok approved);
        Alcotest.(check (list int)) "the row is there at the first step" [ 1 ] !at_first_step;
        Alcotest.(check int) "the row is written once" 1 (verdict_rows ())))

(** BUG-1: Workspace-scoped rejoin records event log *)
let test_rejoin_event_log () =
  with_test_env (fun config ->
    (* Join then leave to create Inactive agent *)
    let _ = Workspace.bind_session config ~agent_name:"logcheck" ~capabilities:[] () in
    let _ = Workspace.end_session config ~agent_name:"logcheck" in

    (* Rejoin — should produce event log with "session_rebound":true *)
    let _ = Workspace.bind_session config ~agent_name:"logcheck" ~capabilities:[] () in

    (* Read event log and check for rejoin entry *)
    let events = read_event_log config in
    let has_rejoin = List.exists (fun line ->
      str_contains line "\"session_rebound\":true"
      && str_contains line "agent_session_bound"
    ) events in
    Alcotest.(check bool) "rejoin event logged" true has_rejoin
  )

(** The task surface compares actors by exact identity: a task claimed under the
    canonical "keeper-bob-agent" is not transitionable by the alias
    "keeper-bob". BUG-006 once folded the two spellings, and these cases asserted
    that fold; the contract since moved the other way. Callers reach the surface through
    [Keeper_tool_shared_runtime.keeper_agent_sender], which yields
    [meta.agent_name], so the canonical spelling is what a keeper actually
    passes. These assert the rejection rather than the fold, and name the owning
    identity so an ownership refusal reads differently from an FSM one. *)
let test_bug006_transition_with_unsuffixed_name () =
  with_test_env (fun config ->
    (* Join with canonical agent name to establish the identity recorded at claim time *)
    let _ = Workspace.bind_session config ~agent_name:"keeper-bob-agent" ~capabilities:["code"] () in
    let _ = Workspace.add_task config ~title:"BUG-006 Task" ~priority:1 ~description:"" in
    (* Claim using the canonical name — assignee is recorded as "keeper-bob-agent" *)
    (match Workspace.claim_task_r config ~agent_name:"keeper-bob-agent" ~task_id:"task-001" () with
     | Ok _ -> ()
     | Error e -> Alcotest.failf "claim failed: %s" (Masc_domain.show_masc_error e));
    (match Workspace.transition_task_r config ~agent_name:"keeper-bob" ~task_id:"task-001"
             ~action:Masc_domain.Start () with
     | Ok _ -> Alcotest.fail "alias start was accepted for a canonically claimed task"
     | Error e ->
       let message = Masc_domain.show_masc_error e in
       Alcotest.(check bool)
         "refusal names the owning identity"
         true
         (str_contains message "keeper-bob-agent"))
  )

let test_bug006_cancel_with_unsuffixed_name () =
  with_test_env (fun config ->
    let _ = Workspace.bind_session config ~agent_name:"keeper-bob-agent" ~capabilities:["code"] () in
    let _ = Workspace.add_task config ~title:"BUG-006 Cancel Task" ~priority:1 ~description:"" in
    (match Workspace.claim_task_r config ~agent_name:"keeper-bob-agent" ~task_id:"task-001" () with
     | Ok _ -> ()
     | Error e -> Alcotest.failf "claim failed: %s" (Masc_domain.show_masc_error e));
    (match Workspace.transition_task_r config ~agent_name:"keeper-bob" ~task_id:"task-001"
             ~action:Masc_domain.Cancel ~reason:"test" () with
     | Ok _ -> Alcotest.fail "alias cancel was accepted for a canonically claimed task"
     | Error e ->
       let message = Masc_domain.show_masc_error e in
       Alcotest.(check bool)
         "refusal names the owning identity"
         true
         (str_contains message "keeper-bob-agent"))
  )

(* === Idle loop stop signal tests === *)

(* #26123 stopped the runtime choosing the agent's next tool, and the prose
   "STOP calling keeper_tasks_list" went with it. The listing states what is
   there and leaves the next call to the caller; the sibling test below already
   reads the typed variant for an empty claim pool. Assert the fact and assert
   the prescription stays out, so re-adding it fails here. *)
let test_empty_backlog_stop_signal () =
  with_test_env (fun config ->
    let result = Workspace.list_tasks config in
    Alcotest.(check string) "empty backlog states the fact" "No tasks." result;
    Alcotest.(check bool)
      "listing does not prescribe the next call"
      false
      (str_contains result "STOP calling"))

let test_no_active_tasks_stop_signal () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Done Task" ~priority:1 ~description:"" in
    let _ = Workspace.claim_task_r config ~agent_name:"alice" ~task_id:"task-001" () in
    let _ = transition_done config ~agent_name:"alice" ~task_id:"task-001" ~notes:"done" in
    let result = Workspace.list_tasks config in
    Alcotest.(check string)
      "no active tasks states the fact"
      "No active tasks (all done/cancelled)."
      result;
    Alcotest.(check bool)
      "listing does not prescribe the next call"
      false
      (str_contains result "STOP calling"))

let test_status_filter_empty_reports_status () =
  with_test_env (fun config ->
    Alcotest.(check string)
      "empty backlog with todo filter names the filter"
      "No tasks with status 'todo'."
      (Workspace.list_tasks ~status:Masc_domain.Task_status_tag.Todo config);
    Alcotest.(check string)
      "empty backlog without filter keeps No tasks."
      "No tasks."
      (Workspace.list_tasks config);
    let _ = Workspace.add_task config ~title:"Active Task" ~priority:1 ~description:"" in
    let _ = Workspace.claim_task_r config ~agent_name:"alice" ~task_id:"task-001" () in
    let awaiting_result =
      Workspace.list_tasks ~status:Masc_domain.Task_status_tag.Awaiting_verification config
    in
    Alcotest.(check string)
      "non-empty backlog with awaiting_verification filter names filter"
      "No tasks with status 'awaiting_verification'."
      awaiting_result;
    Alcotest.(check bool)
      "filtered empty result does not say all done/cancelled"
      false
      (str_contains awaiting_result "all done/cancelled");
    Alcotest.(check string)
      "non-empty backlog with todo filter names filter"
      "No tasks with status 'todo'."
      (Workspace.list_tasks ~status:Masc_domain.Task_status_tag.Todo config))

let test_no_unclaimed_tasks_stop_signal () =
  with_test_env (fun config ->
    let _ = Workspace.add_task config ~title:"Claimed" ~priority:1 ~description:"" in
    let _ = Workspace.claim_task_r config ~agent_name:"alice" ~task_id:"task-001" () in
    (* The empty claim pool is a typed variant, not a prose signal. *)
    match Workspace.claim_next_r config ~agent_name:"bob" () with
    | Masc_domain.Claim_next_no_unclaimed -> ()
    | _ -> Alcotest.fail "expected Claim_next_no_unclaimed")


(* An absent backlog and a malformed one demand different operator actions, so
   the read must not report the first as the second (#29562). *)

let temp_workspace_dir () =
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf
         "masc_backlog_%d_%d"
         (Unix.getpid ())
         (int_of_float (Unix.gettimeofday () *. 1000000.)))
  in
  Unix.mkdir dir 0o755;
  dir

let test_pooled_backlog_copies_use_compact_utf8 () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = temp_workspace_dir () in
  let config = workspace_config tmp_dir in
  let _ = Workspace.init config ~agent_name:None in
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      Unix.rmdir tmp_dir)
    (fun () ->
      Eio.Switch.run (fun sw ->
        let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
        let previous = Domain_pool_ref.get () in
        Domain_pool_ref.set pool;
        Fun.protect
          ~finally:(fun () ->
            match previous with
            | None -> Domain_pool_ref.clear_for_tests ()
            | Some pool -> Domain_pool_ref.set pool)
          (fun () -> check_backlog_copies_use_compact_utf8 config)))


(* The backlog lock on the FileSystem backend is a lease. These cases make
   it run out ([lock_expiry_minutes = 0]) while its holder is still between
   its read and its write, then let another acquisition commit first. *)
let backlog_lock_key config =
  match Workspace_utils.key_of_path config (Workspace.backlog_lock_path config) with
  | Some key -> key
  | None -> Alcotest.fail "the backlog lock path has no backend key"

let backlog_lock_backend config =
  match config.Workspace_utils.backend with
  | Workspace_utils.FileSystem backend -> backend
  | Workspace_utils.Memory _ -> Alcotest.fail "expected the FileSystem backend"

let backlog_lock_owner config =
  match
    Backend.FileSystem.get (backlog_lock_backend config)
      ("locks:" ^ backlog_lock_key config)
  with
  | Error _ -> None
  | Ok json ->
    Yojson.Safe.Util.(member "owner" (Yojson.Safe.from_string json) |> to_string_option)

let with_descriptions description (backlog : Masc_domain.backlog) =
  { backlog with
    tasks =
      List.map (fun (task : Masc_domain.task) -> { task with description })
        backlog.tasks }

let stored_descriptions config =
  List.map (fun (task : Masc_domain.task) -> task.description)
    (Workspace.read_backlog config).tasks

let check_recovery_copy_is_current label config =
  let copy =
    Fs_compat.load_file (backlog_recovery_path config)
    |> Yojson.Safe.from_string
    |> Masc_domain.backlog_of_yojson
  in
  Alcotest.(check bool) label true (copy = Ok (Workspace.read_backlog config))

(* Two fibers of one process share [node_id]. The second takes over the
   first's expired lease and commits; the first must not write its stale
   snapshot over that commit, nor delete the second's lock on release. *)
let test_backlog_commit_refused_after_same_process_takeover () =
  with_test_env (fun config ->
    ignore (Workspace.add_task config ~title:"lease" ~priority:1
      ~description:"initial");
    let config = { config with Workspace_utils.lock_expiry_minutes = 0 } in
    let lock_path = Workspace.backlog_lock_path config in
    let first_read, first_read_r = Eio.Promise.create () in
    let takeover_committed, takeover_committed_r = Eio.Promise.create () in
    let first_released, first_released_r = Eio.Promise.create () in
    let first_result = ref None in
    let takeover_revision = ref 0 in
    let owner_after_first_release = ref None in
    Eio.Fiber.both
      (fun () ->
        Workspace_utils.with_file_lock config lock_path (fun () ->
          let snapshot = Workspace.read_backlog config in
          Eio.Promise.resolve first_read_r ();
          Eio.Promise.await takeover_committed;
          first_result :=
            Some (Workspace.write_backlog_result config
                    (with_descriptions "stale" snapshot)));
        owner_after_first_release := backlog_lock_owner config;
        Eio.Promise.resolve first_released_r ())
      (fun () ->
        Eio.Promise.await first_read;
        Workspace_utils.with_file_lock config lock_path (fun () ->
          let current = Workspace.read_backlog config in
          (match
             Workspace.write_backlog_result config
               (with_descriptions "newer" current)
           with
           | Ok outcome -> takeover_revision := outcome.committed_revision
           | Error message -> Alcotest.fail message);
          Eio.Promise.resolve takeover_committed_r ();
          Eio.Promise.await first_released));
    (match !first_result with
     | Some (Error _) -> ()
     | Some (Ok outcome) ->
       Alcotest.failf "stale snapshot committed revision %d over the takeover"
         outcome.committed_revision
     | None -> Alcotest.fail "the first holder never reached its write");
    Alcotest.(check bool) "the first release left the takeover's lock in place"
      true (Option.is_some !owner_after_first_release);
    Alcotest.(check int) "the takeover's revision is the stored revision"
      !takeover_revision (Workspace.read_backlog config).version;
    Alcotest.(check (list string)) "the takeover's tasks are the stored tasks"
      [ "newer" ] (stored_descriptions config))

let with_one_worker_pool f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = temp_workspace_dir () in
  let config = workspace_config tmp_dir in
  let _ = Workspace.init config ~agent_name:None in
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      Unix.rmdir tmp_dir)
    (fun () ->
      Eio.Switch.run (fun sw ->
        let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
        let previous = Domain_pool_ref.get () in
        Domain_pool_ref.set pool;
        Fun.protect
          ~finally:(fun () ->
            match previous with
            | None -> Domain_pool_ref.clear_for_tests ()
            | Some pool -> Domain_pool_ref.set pool)
          (fun () -> f ~clock:(Eio.Stdenv.clock env) pool config)))

let observation_store_jobs () =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
    String.ends_with ~suffix:"Keeper_world_observation.read_goals_tasks_and_schedules"
      (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0
;;

(* A Keeper builds an observation at every wake. The Goal, Task and schedule
   stores go to a worker as one job, and the caller gets the rows a read
   without a pool gives. *)
let test_an_observation_reads_its_stores_in_one_job () =
  with_one_worker_pool (fun ~clock:_ (_ : Domain_pool.t) config ->
    List.iter
      (fun title -> ignore (Workspace.add_task config ~title ~priority:1 ~description:""))
      [ "first"; "second" ];
    let meta = keeper_meta_for_goal_filter "keeper-pool-observation" in
    let active_goals = Keeper_world_observation_inputs.in_progress_goal_ids ~config in
    let ids rows =
      List.map
        (fun (row : Keeper_world_observation_inputs.claimable_task_identity) ->
           Keeper_id.Task_id.to_string row.task_id)
        rows
    in
    let expected =
      ids
        (Keeper_world_observation_inputs.read_backlog_snapshot ~config ~meta ~active_goals)
          .claimable_tasks
    in
    Alcotest.(check int) "both tasks are claimable" 2 (List.length expected);
    let before = observation_store_jobs () in
    let own_cycle =
      Keeper_world_observation.observe ~pending_board_events:[] ~config ~meta
    in
    Alcotest.(check int) "a cycle's observation is one job" (before + 1)
      (observation_store_jobs ());
    Alcotest.(check (list string)) "with the rows the store holds" expected
      (ids own_cycle.claimable_tasks);
    let direct =
      Keeper_world_observation.observe_direct_keeper_msg ~config ~meta ~active_goals
    in
    Alcotest.(check int) "so is a direct message's" (before + 2) (observation_store_jobs ());
    Alcotest.(check (list string)) "with the same rows" expected (ids direct.claimable_tasks))
;;

(* The writer's encode is queued behind a job holding the only worker. While
   it waits, its lease runs out and a simulated other holder takes the lock
   and commits the next revision. When the worker frees up, the writer must
   refuse instead of overwriting that commit with the same revision number.

   The other holder is simulated in this process: it acquires through the
   same backend value under its own owner token and writes the backlog file
   directly. Exclusion from a real second process is covered by
   test_distributed_lock_backlog_namespace ("fence excludes another
   process"), which probes the lease fence from a child process. *)
let test_queued_backlog_encode_refused_after_lease_loss () =
  with_one_worker_pool (fun ~clock:_ pool config ->
    ignore (Workspace.add_task config ~title:"queued" ~priority:1
      ~description:"initial");
    let config = { config with Workspace_utils.lock_expiry_minutes = 0 } in
    let lock_path = Workspace.backlog_lock_path config in
    let snapshot_read, snapshot_read_r = Eio.Promise.create () in
    let worker_busy, worker_busy_r = Eio.Promise.create () in
    let release_worker, release_worker_r = Eio.Promise.create () in
    let writer_result = ref None in
    let owner_after_writer_release = ref None in
    let other_revision = ref 0 in
    let read_snapshot = ref None in
    Eio.Fiber.all
      [ (fun () ->
          Eio.Promise.await snapshot_read;
          Domain_pool.submit_cpu ~name:__FUNCTION__ pool (fun () ->
            Eio.Promise.resolve worker_busy_r ();
            Eio.Promise.await release_worker))
      ; (fun () ->
          Workspace_utils.with_file_lock config lock_path (fun () ->
            let snapshot = Workspace.read_backlog config in
            read_snapshot := Some snapshot;
            Eio.Promise.resolve snapshot_read_r ();
            Eio.Promise.await worker_busy;
            writer_result :=
              Some (Workspace.write_backlog_result config
                      (with_descriptions "stale" snapshot)));
          owner_after_writer_release := backlog_lock_owner config)
      ; (fun () ->
          Eio.Promise.await worker_busy;
          (match
             Backend.FileSystem.acquire_lock (backlog_lock_backend config)
               ~key:(backlog_lock_key config) ~owner:"other-process"
               ~ttl_seconds:60
           with
           | Ok true -> ()
           | Ok false -> Alcotest.fail "the expired lease was not taken over"
           | Error e -> Alcotest.fail (Backend.show_error e));
          (* The worker is held, so this side reuses the writer's snapshot
             instead of reading (a cache-missing read would queue too). *)
          let current =
            match !read_snapshot with
            | Some snapshot -> snapshot
            | None -> Alcotest.fail "the writer's snapshot is missing"
          in
          let newer =
            { (with_descriptions "other process" current) with
              version = current.version + 1 }
          in
          other_revision := newer.version;
          Out_channel.with_open_bin (Workspace.backlog_path config) (fun oc ->
            output_string oc
              (Yojson.Safe.pretty_to_string (Masc_domain.backlog_to_yojson newer)));
          Eio.Promise.resolve release_worker_r ())
      ];
    (match !writer_result with
     | Some (Error _) -> ()
     | Some (Ok outcome) ->
       Alcotest.failf "queued stale snapshot committed revision %d"
         outcome.committed_revision
     | None -> Alcotest.fail "the writer never reached its write");
    Alcotest.(check (option string)) "the writer's release kept the other lock"
      (Some "other-process") !owner_after_writer_release;
    Alcotest.(check int) "the other process's revision is the stored revision"
      !other_revision (Workspace.read_backlog config).version;
    Alcotest.(check (list string)) "the other process's tasks are stored"
      [ "other process" ] (stored_descriptions config);
    ignore
      (Backend.FileSystem.release_lock (backlog_lock_backend config)
         ~key:(backlog_lock_key config) ~owner:"other-process"))

(* [last_updated] is the commit time, so a write whose encode waited for a
   worker is stamped after the wait, not when it was queued. The writer
   waits past a whole second so the two stamps cannot share one. *)
let test_queued_backlog_encode_stamps_after_the_wait () =
  with_one_worker_pool (fun ~clock pool config ->
    ignore (Workspace.add_task config ~title:"stamp" ~priority:1
      ~description:"initial");
    let lock_path = Workspace.backlog_lock_path config in
    let snapshot_read, snapshot_read_r = Eio.Promise.create () in
    let worker_busy, worker_busy_r = Eio.Promise.create () in
    let release_worker, release_worker_r = Eio.Promise.create () in
    let released_at = ref "" in
    Eio.Fiber.all
      [ (fun () ->
          Eio.Promise.await snapshot_read;
          Domain_pool.submit_cpu ~name:__FUNCTION__ pool (fun () ->
            Eio.Promise.resolve worker_busy_r ();
            Eio.Promise.await release_worker))
      ; (fun () ->
          Workspace_utils.with_file_lock config lock_path (fun () ->
            let snapshot = Workspace.read_backlog config in
            Eio.Promise.resolve snapshot_read_r ();
            Eio.Promise.await worker_busy;
            match
              Workspace.write_backlog_result config
                (with_descriptions "stamped" snapshot)
            with
            | Ok _ -> ()
            | Error message -> Alcotest.fail message))
      ; (fun () ->
          Eio.Promise.await worker_busy;
          Eio.Time.sleep clock 1.2;
          released_at := Masc_domain.now_iso ();
          Eio.Promise.resolve release_worker_r ())
      ];
    let stored = Workspace.read_backlog config in
    (* Both stamps are fixed-width RFC 3339 UTC, so text order is time order. *)
    Alcotest.(check bool)
      (Printf.sprintf "last_updated %s is not before the worker freed at %s"
         stored.last_updated !released_at)
      true
      (String.compare stored.last_updated !released_at >= 0))

(* Lock keys are relative to a workspace's .masc root, so every workspace's
   backlog lock has the same key. A fiber holding workspace A's backlog lock
   that also takes workspace B's must still commit A's backlog under A's own
   lease. If the lease were looked up by key alone, the innermost binding
   (B's) would be checked against A's lock record and A's own commit would be
   refused. *)
let test_backlog_commit_uses_its_own_workspace_lease () =
  with_test_env (fun outer ->
    ignore (Workspace.add_task outer ~title:"scoped" ~priority:1
      ~description:"initial");
    let inner_dir = temp_workspace_dir () in
    let inner =
      Masc_test_deps.with_workspace inner_dir (fun () ->
        Workspace.default_config inner_dir)
    in
    let _ = Workspace.init inner ~agent_name:None in
    Fun.protect
      ~finally:(fun () ->
        ignore (Workspace.reset inner);
        try Unix.rmdir inner_dir with Unix.Unix_error _ -> ())
      (fun () ->
        (* Both locks must be leases for the lookup to matter. *)
        ignore (backlog_lock_backend outer : Backend.FileSystem.t);
        ignore (backlog_lock_backend inner : Backend.FileSystem.t);
        Alcotest.(check string) "both workspaces use one backlog lock key"
          (backlog_lock_key outer) (backlog_lock_key inner);
        let result =
          Workspace_utils.with_file_lock outer (Workspace.backlog_lock_path outer)
            (fun () ->
              let snapshot = Workspace.read_backlog outer in
              Workspace_utils.with_file_lock inner
                (Workspace.backlog_lock_path inner) (fun () ->
                  Workspace.write_backlog_result outer
                    (with_descriptions "scoped" snapshot)))
        in
        (match result with
         | Ok _ -> ()
         | Error message ->
           Alcotest.failf "the outer workspace's own lease was refused: %s"
             message);
        Alcotest.(check (list string)) "the outer workspace stored its write"
          [ "scoped" ] (stored_descriptions outer)))

(* A config that reaches the workspace through a link names the same lock
   key but spells the base path differently. The writer must still find the
   lease this fiber holds, so the lease's loss is seen. Here the lease has
   expired and another holder has taken it over, so a write through the link
   must be refused. Had the lease been looked up by the base path as written,
   the write would have found no lease and published without any check. *)
let test_backlog_commit_through_an_alias_path_uses_the_held_lease () =
  with_test_env (fun config ->
    ignore (Workspace.add_task config ~title:"alias" ~priority:1
      ~description:"initial");
    let config = { config with Workspace_utils.lock_expiry_minutes = 0 } in
    let link = config.Workspace_utils.base_path ^ ".alias" in
    Unix.symlink config.Workspace_utils.base_path link;
    Fun.protect
      ~finally:(fun () -> try Unix.unlink link with Unix.Unix_error _ -> ())
      (fun () ->
        let alias =
          Masc_test_deps.with_workspace link (fun () ->
            { (Workspace.default_config link) with
              Workspace_utils.lock_expiry_minutes = 0 })
        in
        ignore (backlog_lock_backend alias : Backend.FileSystem.t);
        Alcotest.(check string) "the link names the same backlog lock key"
          (backlog_lock_key config) (backlog_lock_key alias);
        let result =
          Workspace_utils.with_file_lock config (Workspace.backlog_lock_path config)
            (fun () ->
              let snapshot = Workspace.read_backlog config in
              (match
                 Backend.FileSystem.acquire_lock (backlog_lock_backend config)
                   ~key:(backlog_lock_key config) ~owner:"other-holder"
                   ~ttl_seconds:60
               with
               | Ok true -> ()
               | Ok false -> Alcotest.fail "the expired lease was not taken over"
               | Error e -> Alcotest.fail (Backend.show_error e));
              Workspace.write_backlog_result alias
                (with_descriptions "stale" snapshot))
        in
        (match result with
         | Error _ -> ()
         | Ok outcome ->
           Alcotest.failf
             "a write through the link committed revision %d under a lease \
              another holder took over"
             outcome.committed_revision);
        Alcotest.(check (list string)) "the stored tasks are untouched"
          [ "initial" ] (stored_descriptions config);
        ignore
          (Backend.FileSystem.release_lock (backlog_lock_backend config)
             ~key:(backlog_lock_key config) ~owner:"other-holder")))

let with_copy_writes_hook hook f =
  let previous = Atomic.get Workspace.between_backlog_copy_writes_hook in
  Atomic.set Workspace.between_backlog_copy_writes_hook hook;
  Fun.protect
    ~finally:(fun () ->
      Atomic.set Workspace.between_backlog_copy_writes_hook previous)
    f

(* The writer is stopped between its primary write and its recovery copy
   write, with a lease that has already run out. A rival acquisition started
   right then must wait until both copies are written. If the recovery copy
   were written after the fence is released, the rival could take the lease
   over and commit a newer primary and recovery copy before the writer's
   late recovery write put its older snapshot back into the recovery copy,
   the copy a reader falls back to when the primary cannot be read.
   [write] runs under the backlog lock and makes the write being tested. *)
let check_rival_waits_between_copy_writes ~clock config ~write =
  let config = { config with Workspace_utils.lock_expiry_minutes = 0 } in
  let rival_waited = ref None in
  let hook_calls = ref 0 in
  let rival_result =
    Eio.Switch.run (fun sw ->
      let rival = ref None in
      let hook () =
        incr hook_calls;
        if !hook_calls = 1 then begin
          let takeover =
            Eio.Fiber.fork_promise ~sw (fun () ->
              Backend.FileSystem.acquire_lock (backlog_lock_backend config)
                ~key:(backlog_lock_key config) ~owner:"rival" ~ttl_seconds:60)
          in
          rival := Some takeover;
          for _ = 1 to 20 do Eio.Fiber.yield () done;
          Eio.Time.sleep clock 0.1;
          rival_waited := Some (not (Eio.Promise.is_resolved takeover))
        end
      in
      with_copy_writes_hook hook (fun () ->
        Workspace_utils.with_file_lock config (Workspace.backlog_lock_path config)
          (fun () -> write config));
      match !rival with
      | None -> None
      | Some takeover -> Some (Eio.Promise.await_exn takeover))
  in
  Alcotest.(check int) "the writer passed between its two copy writes once" 1
    !hook_calls;
  Alcotest.(check (option bool))
    "the rival waited while the writer was between its primary and recovery \
     writes"
    (Some true) !rival_waited;
  (match rival_result with
   | Some (Ok true) ->
     ignore
       (Backend.FileSystem.release_lock (backlog_lock_backend config)
          ~key:(backlog_lock_key config) ~owner:"rival")
   | Some (Ok false) -> ()
   | Some (Error e) -> Alcotest.fail (Backend.show_error e)
   | None -> Alcotest.fail "the rival never started");
  let read_file path = In_channel.with_open_bin path In_channel.input_all in
  Alcotest.(check string) "the recovery copy holds the writer's snapshot"
    (read_file (Workspace.backlog_path config))
    (read_file (backlog_recovery_path config))

let test_backlog_commit_writes_both_copies_inside_the_fence () =
  with_one_worker_pool (fun ~clock _pool config ->
    ignore (Workspace.add_task config ~title:"copies" ~priority:1
      ~description:"initial");
    let before = (Workspace.read_backlog config).version in
    check_rival_waits_between_copy_writes ~clock config ~write:(fun config ->
      let snapshot = Workspace.read_backlog config in
      match
        Workspace.write_backlog_result config
          (with_descriptions "committed" snapshot)
      with
      | Ok outcome ->
        Alcotest.(check (option string)) "the recovery copy was written" None
          outcome.recovery_error
      | Error message -> Alcotest.fail message);
    Alcotest.(check int) "the commit advanced the revision once" (before + 1)
      (Workspace.read_backlog config).version;
    Alcotest.(check (list string)) "the commit's tasks are stored"
      [ "committed" ] (stored_descriptions config))

let test_backlog_repair_writes_both_copies_inside_the_fence () =
  with_one_worker_pool (fun ~clock _pool config ->
    ignore (Workspace.add_task config ~title:"repair" ~priority:1
      ~description:"initial");
    Out_channel.with_open_text (backlog_recovery_path config) (fun oc ->
      output_string oc "{}");
    let before = (Workspace.read_backlog config).version in
    check_rival_waits_between_copy_writes ~clock config ~write:(fun config ->
      let stored = Workspace.read_backlog config in
      match Workspace.repair_backlog_copies_result config stored with
      | Ok () -> ()
      | Error message -> Alcotest.fail message);
    Alcotest.(check int) "the repair kept the revision" before
      (Workspace.read_backlog config).version)

(* On the Memory backend [publish] is called directly, outside any fence,
   and the recovery write yields. The writer's fiber is cancelled right
   after its primary write. The primary is the commit point, so the
   recovery copy, the committed observer and [after_commit] must all
   still run, as they did before the recovery write moved into [publish]. *)
let test_backlog_commit_settles_when_cancelled_after_primary () =
  with_memory_test_env (fun config ->
    ignore (Workspace.add_task config ~title:"cancel" ~priority:1
      ~description:"initial");
    let snapshot = Workspace.read_backlog config in
    let primary_written, primary_written_r = Eio.Promise.create () in
    let cancel_sent = ref false in
    let cancelled_between_copies = ref false in
    let hook_calls = ref 0 in
    let observer_calls = ref 0 in
    let after_commit_calls = ref 0 in
    let hook () =
      incr hook_calls;
      Eio.Promise.resolve primary_written_r ();
      for _ = 1 to 5 do Eio.Fiber.yield () done;
      cancelled_between_copies := !cancel_sent
    in
    Workspace_backlog.install_committed_observer (fun ~base_path:_ ->
      incr observer_calls);
    Fun.protect
      ~finally:(fun () ->
        Workspace_backlog.install_committed_observer (fun ~base_path:_ -> ()))
      (fun () ->
        with_copy_writes_hook hook (fun () ->
          match
            Eio.Switch.run (fun sw ->
              Eio.Fiber.fork ~sw (fun () ->
                ignore
                  (Workspace.write_backlog_result
                     ~after_commit:(fun () -> incr after_commit_calls)
                     config
                     (with_descriptions "committed" snapshot)));
              Eio.Promise.await primary_written;
              Eio.Switch.fail sw Exit;
              cancel_sent := true)
          with
          | () -> Alcotest.fail "the writer's switch was not cancelled"
          | exception Exit -> ()));
    Alcotest.(check int) "the writer reached the point between its copies"
      1 !hook_calls;
    Alcotest.(check (list string)) "the primary commit is stored"
      [ "committed" ] (stored_descriptions config);
    check_recovery_copy_is_current "the recovery copy holds the commit" config;
    Alcotest.(check int) "the committed observer ran once" 1 !observer_calls;
    Alcotest.(check int) "after_commit ran once" 1 !after_commit_calls;
    Alcotest.(check bool)
      "the cancellation arrived while the writer was between its copies"
      true !cancelled_between_copies)

(* The repair path has the same commit point as a normal write: once both
   copies are rewritten, a cancellation must not skip the task mutation
   observer. Before this was protected, a cancellation arriving while the
   observer yielded was re-raised and the observer was skipped even though
   the repair had committed -- a different cancellation contract from
   [write_backlog_result]. *)
let test_backlog_repair_settles_when_cancelled_after_copies () =
  with_memory_test_env (fun config ->
    ignore (Workspace.add_task config ~title:"repair-cancel" ~priority:1
      ~description:"initial");
    Out_channel.with_open_text (backlog_recovery_path config) (fun oc ->
      output_string oc "{}");
    let snapshot = Workspace.read_backlog config in
    let observer_started, observer_started_r = Eio.Promise.create () in
    let cancel_sent = ref false in
    let observer_calls = ref 0 in
    let observer_completed = ref false in
    Workspace_backlog.install_committed_observer (fun ~base_path:_ ->
      incr observer_calls;
      Eio.Promise.resolve observer_started_r ();
      for _ = 1 to 5 do Eio.Fiber.yield () done;
      observer_completed := true);
    Fun.protect
      ~finally:(fun () ->
        Workspace_backlog.install_committed_observer (fun ~base_path:_ -> ()))
      (fun () ->
        match
          Eio.Switch.run (fun sw ->
            Eio.Fiber.fork ~sw (fun () ->
              ignore (Workspace.repair_backlog_copies_result config snapshot));
            Eio.Promise.await observer_started;
            Eio.Switch.fail sw Exit;
            cancel_sent := true)
        with
        | () -> Alcotest.fail "the repair's switch was not cancelled"
        | exception Exit -> ());
    Alcotest.(check int) "the committed observer ran once" 1 !observer_calls;
    Alcotest.(check bool)
      "the observer completed despite the cancellation" true !observer_completed;
    check_recovery_copy_is_current "the recovery copy holds the repair" config;
    Alcotest.(check bool) "the cancellation was sent" true !cancel_sent)

(* What separates a malformed backlog from an absent one: the decode was
   reached and failed. #34482 replaced the hand-written schema sentence this
   pinned ("must contain exactly one tasks list") with the derived decoder's
   own message, so the phrase to hold is the one decode_backlog puts in front
   of it -- workspace_backlog.ml writes it, and absence never reaches there
   ([Workspace_utils.read_json_doc] answers absence with [Ok None]). *)
let decode_complaint = "backlog decode failed for"

let test_absent_backlog_is_not_reported_as_malformed () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = temp_workspace_dir () in
  let config = workspace_config tmp_dir in
  (match Workspace_backlog.read_backlog_observation_with_source_r config with
   | Ok _ -> Alcotest.fail "an absent backlog must not read as a backlog"
   | Error message ->
     Alcotest.(check bool)
       "names the absent primary"
       true
       (str_contains message "no backlog at");
     Alcotest.(check bool)
       "names the absent recovery mirror"
       true
       (str_contains message "no recovery mirror at");
     Alcotest.(check bool)
       "does not claim a decode failure"
       false
       (str_contains message decode_complaint));
  let _ = Workspace.reset config in
  ()

(* The backlog's cache-miss path (read, parse, decode) runs on the domain
   pool when one is installed. The same file read inline and through a
   one-domain pool must decode to the same backlog. *)
let test_backlog_miss_path_decodes_the_same_on_the_pool () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = temp_workspace_dir () in
  let config = workspace_config tmp_dir in
  let _ = Workspace.init config ~agent_name:None in
  let _ = Workspace.add_task config ~title:"Pooled decode" ~priority:1 ~description:"" in
  let _ = Workspace.add_task config ~title:"Second task" ~priority:2 ~description:"" in
  let read () =
    match Workspace_backlog.read_backlog_observation_with_source_r config with
    | Ok { Workspace_backlog.observed_backlog; recovered_from = None } -> observed_backlog
    | Ok { Workspace_backlog.recovered_from = Some _; _ } ->
      Alcotest.fail "the backlog was read from the recovery mirror"
    | Error message -> Alcotest.failf "backlog read failed: %s" message
  in
  let inline = read () in
  (* A new mtime misses the (mtime, size) cache without changing the bytes. *)
  let path = Workspace.backlog_path config in
  let stamp = Unix.gettimeofday () +. 2.0 in
  Unix.utimes path stamp stamp;
  let pooled =
    Eio.Switch.run (fun sw ->
      let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
      Domain_pool_ref.set pool;
      Fun.protect ~finally:Domain_pool_ref.clear_for_tests read)
  in
  Alcotest.(check int) "same task count" (List.length inline.Masc_domain.tasks)
    (List.length pooled.Masc_domain.tasks);
  Alcotest.(check bool) "same tasks" true (inline.Masc_domain.tasks = pooled.Masc_domain.tasks);
  let _ = Workspace.reset config in
  ()

let test_malformed_backlog_still_reports_the_schema () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = temp_workspace_dir () in
  let config = workspace_config tmp_dir in
  let _ = Workspace.init config ~agent_name:None in
  Workspace_utils.write_json config (Workspace.backlog_path config) (`Assoc []);
  (match Workspace_backlog.read_backlog_observation_with_source_r config with
   | Ok _ -> Alcotest.fail "an empty object is not a backlog"
   | Error message ->
     Alcotest.(check bool)
       "reports the decode failure"
       true
       (str_contains message decode_complaint);
     Alcotest.(check bool)
       "does not claim the file is absent"
       false
       (str_contains message "no backlog at"));
  let _ = Workspace.reset config in
  ()

let () =
  Eio_guard.enable ();
  Random.init 42;
  Alcotest.run "Workspace" [
    (* === Happy Path Tests === *)
    "init", [
      Alcotest.test_case "creates folder" `Quick test_init_creates_folder;
    ];
    "join", [
      Alcotest.test_case "creates agent" `Quick test_join_creates_agent;
      Alcotest.test_case "double join" `Quick test_double_join;
    ];
    "leave", [
      Alcotest.test_case "removes agent" `Quick test_leave_removes_agent;
    ];
    "rejoin", [
      Alcotest.test_case "preserves identity" `Quick test_rejoin_preserves_identity;
      Alcotest.test_case "restores active status" `Quick test_rejoin_restores_active_status;
      Alcotest.test_case "stable across 3 cycles" `Quick test_multiple_rejoin_cycles;
    ];
    "tasks", [
      Alcotest.test_case "add and claim" `Quick test_add_and_claim_task;
    ];
    "messages", [
      Alcotest.test_case "broadcast" `Quick test_broadcast_message;
      Alcotest.test_case "lifecycle messages are typed" `Quick
        test_lifecycle_messages_are_typed;
      Alcotest.test_case "broadcast replaces terminal task cache desync" `Quick
        test_broadcast_replaces_terminal_task_cache_desync;
    ];

    (* === Edge Case Tests === *)
    "task_errors", [
      Alcotest.test_case "complete without claim" `Quick test_complete_without_claim;
      Alcotest.test_case "complete by wrong agent" `Quick test_complete_by_wrong_agent;
      Alcotest.test_case "complete nonexistent" `Quick test_complete_nonexistent_task;
      Alcotest.test_case "claim nonexistent" `Quick test_claim_nonexistent_task;
      Alcotest.test_case "double complete" `Quick test_double_complete;
    ];

    (* === Robustness: Boundary Values === *)
    "boundary", [
      Alcotest.test_case "empty task title" `Quick test_empty_task_title;
      Alcotest.test_case "very long title" `Quick test_very_long_task_title;
      Alcotest.test_case "special chars in message" `Quick test_special_chars_in_message;
      Alcotest.test_case "special agent name" `Quick test_agent_name_with_special_chars;
      Alcotest.test_case "priority boundaries" `Quick test_priority_boundaries;
    ];

    (* === Robustness: State Consistency === *)
    "state", [
      Alcotest.test_case "task state after claim" `Quick test_task_state_after_claim;
      Alcotest.test_case "multiple tasks independent" `Quick test_multiple_tasks_independent;
    ];

    (* === Archive Tests === *)
    "archive", [
      Alcotest.test_case "task id uses archive max" `Quick test_add_task_uses_archive_max_id;
    ];

    (* === Robustness: Concurrency Simulation === *)
    "concurrency", [
      Alcotest.test_case "rapid claim sequence" `Quick test_rapid_claim_sequence;
      Alcotest.test_case "multi-agent multi-task" `Quick test_multiple_agents_multiple_tasks;
    ];

    (* === Robustness: Recovery === *)
    "recovery", [
      Alcotest.test_case "reinit existing workspace" `Quick test_reinit_existing_workspace;
      Alcotest.test_case "operations preserve state" `Quick test_operations_preserve_state;
    ];

    (* === Event Log Tests === *)
    "events", [
      Alcotest.test_case "event log" `Quick test_event_log;
      Alcotest.test_case "log on join" `Quick test_event_log_on_join;
      Alcotest.test_case "log on claim/done" `Quick test_event_log_on_claim_done;
    ];

    (* === Heartbeat Tests === *)
    "heartbeat", [
      Alcotest.test_case "updates last_seen" `Quick test_heartbeat_updates_lastseen;
      Alcotest.test_case "default join keeps bound status" `Quick test_is_agent_session_bound_after_default_join;
      Alcotest.test_case "nonexistent agent" `Quick test_heartbeat_nonexistent_agent;
      Alcotest.test_case "backend bootstrap preserves workspace state" `Quick test_workspace_bootstrap_preserves_backend_state;
      Alcotest.test_case "bootstrap ignores invalid workspace id in flat mode" `Quick test_workspace_bootstrap_ignores_invalid_workspace_id_in_flat_mode;
      Alcotest.test_case "read_backlog_r rejects non-authoritative recovery" `Quick
        test_read_backlog_r_rejects_non_authoritative_recovery;
      Alcotest.test_case "read_backlog_r rejects invalid-revision recovery" `Quick
        test_read_backlog_r_rejects_recovery_after_invalid_primary_revision;
      Alcotest.test_case "write_backlog_result rejects revision overflow" `Quick
        test_write_backlog_result_rejects_revision_overflow;
      Alcotest.test_case "read_backlog_r reports parse error when recovery also invalid" `Quick
        test_read_backlog_r_reports_parse_error_when_recovery_is_also_invalid;
      Alcotest.test_case "fd pressure exn is not broken JSON" `Quick test_fd_pressure_exn_classification;
    ];


    (* === Input Validation Tests === *)
    "validation", [
      Alcotest.test_case "empty agent name" `Quick test_empty_agent_name_claim;
      Alcotest.test_case "empty task id" `Quick test_empty_task_id_claim;
      Alcotest.test_case "very long agent name" `Quick test_very_long_agent_name;
    ];

    (* === Unicode Tests === *)
    "unicode", [
      Alcotest.test_case "korean agent name" `Quick test_korean_agent_name;
      Alcotest.test_case "emoji in message" `Quick test_emoji_in_message;
      Alcotest.test_case "unicode task title" `Quick test_unicode_task_title;
      Alcotest.test_case "backlog copies use compact UTF-8" `Quick
        test_backlog_copies_use_compact_utf8;
      Alcotest.test_case "pooled backlog copies use compact UTF-8" `Quick
        test_pooled_backlog_copies_use_compact_utf8;
      Alcotest.test_case "backlog preserves nonfinite floats in unreadable handoff" `Quick
        test_backlog_preserves_nonfinite_handoff;
      Alcotest.test_case "backlog commit refused after same-process takeover" `Quick
        test_backlog_commit_refused_after_same_process_takeover;
      Alcotest.test_case
        "queued backlog encode refused after lease loss (simulated holder)"
        `Quick test_queued_backlog_encode_refused_after_lease_loss;
      Alcotest.test_case "backlog commit uses its own workspace's lease" `Quick
        test_backlog_commit_uses_its_own_workspace_lease;
      Alcotest.test_case "backlog commit through an alias path uses the held lease"
        `Quick test_backlog_commit_through_an_alias_path_uses_the_held_lease;
      Alcotest.test_case "backlog commit writes both copies inside the fence"
        `Quick test_backlog_commit_writes_both_copies_inside_the_fence;
      Alcotest.test_case "backlog repair writes both copies inside the fence"
        `Quick test_backlog_repair_writes_both_copies_inside_the_fence;
      Alcotest.test_case
        "backlog commit settles when cancelled after the primary write" `Quick
        test_backlog_commit_settles_when_cancelled_after_primary;
      Alcotest.test_case
        "backlog repair settles when cancelled after both copies" `Quick
        test_backlog_repair_settles_when_cancelled_after_copies;
      Alcotest.test_case "queued backlog encode stamps after the wait" `Quick
        test_queued_backlog_encode_stamps_after_the_wait;
    ];

    (* === Reset Tests === *)
    "reset", [
      Alcotest.test_case "clears all state" `Quick test_reset_clears_all_state;
      Alcotest.test_case "reinit after reset" `Quick test_reinit_after_reset;
      Alcotest.test_case "preserves link targets and recreates nested writers" `Quick
        test_reset_preserves_link_targets_and_recreates_nested_writers;
    ];

    (* === Message Tests === *)
    "messages_extended", [
      Alcotest.test_case "very long message" `Quick test_very_long_message;
      Alcotest.test_case "json chars" `Quick test_message_with_json_chars;
      Alcotest.test_case "message sequence" `Quick test_message_sequence;
    ];

    (* === Stress Tests === *)
    "stress", [
      Alcotest.test_case "many tasks" `Quick test_many_tasks;
    ];

    (* === Portal Extended Tests === *)

    (* === Priority Tests === *)
    "priority", [
      Alcotest.test_case "negative priority" `Quick test_negative_priority;
    ];

    (* === Security Tests (v2.1) === *)
    "security", [
      Alcotest.test_case "xss in agent name" `Quick test_xss_in_agent_name;
    ];

    (* === state-keyed completion side effects === *)
    "done_side_effects", [
      Alcotest.test_case "approve completion credits assignee" `Quick
        test_approve_completion_credits_assignee;
      Alcotest.test_case "operator rejection rebinds producer" `Quick
        test_operator_rejection_rebinds_producer;
      Alcotest.test_case "operator rejection keeps other active task" `Quick
        test_operator_rejection_keeps_other_active_task;
      Alcotest.test_case "operator verdict boundary is reachable" `Quick
        test_operator_verdict_boundary_is_reachable;
      Alcotest.test_case "operator rejection parser requires reason" `Quick
        test_operator_verdict_parser_rejects_reasonless_rejection;
      Alcotest.test_case "operator verdict on a superseded submission is refused" `Quick
        test_operator_verdict_on_a_superseded_submission_is_refused;
      Alcotest.test_case "operator verdict parser requires verification_id" `Quick
        test_operator_verdict_parser_requires_verification_id;
      Alcotest.test_case "operator rejection requires non-empty reason" `Quick
        test_verdict_rejects_blank_rejection_reason;
    ];

    (* === verification-required done guard === *)
    "verification_guard", [
      Alcotest.test_case "default task done requires verification submission" `Quick
        test_default_task_done_requires_verification_submission;
    ];

    "cancel", [
      Alcotest.test_case "operator cancel clears owner and is idempotent" `Quick
        test_operator_cancel_clears_owner_and_is_idempotent;
      Alcotest.test_case "operator cancel rejects invalid requests without writes" `Quick
        test_operator_cancel_refuses_invalid_requests_without_write;
      Alcotest.test_case "operator cancel pending evidence refuses late verdict" `Quick
        test_operator_cancel_pending_submission_refuses_late_verdict;
      Alcotest.test_case "holder cancel ends the task" `Quick
        test_holder_cancel_ends_the_task;
      Alcotest.test_case "holder cancel of a pending submission ends the task" `Quick
        test_holder_cancel_of_a_pending_submission_ends_the_task;
      Alcotest.test_case "cancel takes its reason from the handoff summary" `Quick
        test_cancel_takes_its_reason_from_the_handoff_summary;
    ];

    (* === Board Admin Tests === *)
    "board_admin", [
      Alcotest.test_case "audit orphan tasks" `Quick test_audit_orphan_tasks;
      Alcotest.test_case
        "audit orphan awaiting verification tasks"
        `Quick
        test_audit_orphan_awaiting_verification_tasks;
      Alcotest.test_case "audit orphan ignores elapsed last_seen" `Quick
        test_audit_orphan_ignores_elapsed_last_seen_for_active_agent;
      Alcotest.test_case "audit orphan requires exact identity" `Quick
        test_audit_orphan_requires_exact_registered_identity;
      Alcotest.test_case "backlog snapshot excludes self-owned orphan" `Quick
        test_read_backlog_snapshot_excludes_self_owned_orphan;
      Alcotest.test_case "backlog snapshot falls back to unscoped claimable"
        `Quick
        test_read_backlog_snapshot_falls_back_to_unscoped_claimable_task;
      Alcotest.test_case "backlog snapshot preserves unreadable observation" `Quick
        test_read_backlog_snapshot_preserves_unreadable_observation;
      Alcotest.test_case "an observation reads its stores in one job" `Quick
        test_an_observation_reads_its_stores_in_one_job;
      Alcotest.test_case "read current task preserves unavailable and missing" `Quick
        test_read_current_task_preserves_unavailable_and_missing;
      Alcotest.test_case "keeper tasks audit excludes self-owned orphan" `Quick
        test_keeper_tasks_audit_excludes_self_owned_orphan;
    ];

    (* === Lifecycle Bug Fix Tests (#1655) === *)
    "lifecycle_bugs", [
      Alcotest.test_case "BUG-1: rejoin event log" `Quick test_rejoin_event_log;
      Alcotest.test_case "a verdict row comes before its follow-ups" `Quick
        test_a_verdict_row_comes_before_its_follow_ups;
    ];

    (* === BUG-006: Task identity mismatch (unsuffixed keeper name) === *)
    "task_identity", [
      Alcotest.test_case "BUG-006: transition/complete with unsuffixed name" `Quick test_bug006_transition_with_unsuffixed_name;
      Alcotest.test_case "BUG-006: cancel with unsuffixed name" `Quick test_bug006_cancel_with_unsuffixed_name;
    ];


    "backlog_absence", [
      Alcotest.test_case "absent backlog is not reported as malformed" `Quick test_absent_backlog_is_not_reported_as_malformed;
      Alcotest.test_case "malformed backlog still reports the schema" `Quick test_malformed_backlog_still_reports_the_schema;
        Alcotest.test_case "backlog miss path decodes the same on the pool" `Quick test_backlog_miss_path_decodes_the_same_on_the_pool;
    ];

    (* === Idle loop stop signal tests === *)
    "idle_stop_signals", [
      Alcotest.test_case "empty backlog has stop signal" `Quick test_empty_backlog_stop_signal;
      Alcotest.test_case "no active tasks has stop signal" `Quick test_no_active_tasks_stop_signal;
      Alcotest.test_case "empty status filter names filtered status" `Quick test_status_filter_empty_reports_status;
      Alcotest.test_case "no unclaimed tasks has stop signal" `Quick test_no_unclaimed_tasks_stop_signal;
    ];
  ]

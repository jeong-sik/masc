open Masc
open Test_workspace_fixture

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
  let _ = Masc_test_deps.add_task config ~title:"Terminal task" ~priority:1 ~description:"" in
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
    (String_util.contains_substring terminal_tasks "task-001"
     && String_util.contains_substring (String.lowercase_ascii terminal_tasks) "done");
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
    (String_util.contains_substring result.rendered "[cache_invalidated]");
  Alcotest.(check bool)
    "delivery exposes the canonical replacement"
    true
    (String_util.contains_substring result.content "[cache_invalidated]");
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
       (String_util.contains_substring msg.content "still lists task-001 as active");
     Alcotest.(check bool)
       "replacement cites terminal task"
       true
       (String_util.contains_substring msg.content (subject ^ " cached task task-001 as active"))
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
    (String_util.contains_substring absent_result.content "[cache_invalidated]");
  Alcotest.(check (option string))
    "absent canonical task cache is cleared"
    None
    (current_task_for subject);

  let _ =
    Masc_test_deps.add_task config ~title:"Active task" ~priority:1 ~description:""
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
    (String_util.contains_substring normal_result.rendered "[cache_invalidated]");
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

(* ============================================================ *)
(* Edge Case & Error Case Tests                                  *)
(* ============================================================ *)

(* Helper to create fresh test environment.
   Eio context + Fs_compat.set_fs are set up in the top-level runner,
   so Workspace.default_config gets FileSystem backend. *)
let test_lifecycle_messages_are_typed () =
  with_test_env (fun config ->
    let join_result = Workspace.bind_session config ~agent_name:"gemini" ~capabilities:[] () in
    Alcotest.(check bool) "join success" true
      (String_util.contains_substring join_result "session bound");

    let messages = Workspace.get_all_messages_raw config ~since_seq:0 in
    let has_msg_type msg_type =
      List.exists
        (fun (message : Masc_domain.message) -> String.equal message.msg_type msg_type)
        messages
    in
    Alcotest.(check bool) "join typed" true (has_msg_type "session_bound");
    Alcotest.(check bool) "lifecycle pings not plain broadcasts" false
      (List.exists
         (fun (message : Masc_domain.message) ->
           String.equal message.msg_type "broadcast"
           && String_util.contains_substring message.content "namespace")
         messages)
  )

let test_messages_are_stored_as_sent () =
  with_test_env (fun config ->
    let sent =
      [ "Hello @gemini!"
      ; "\"double\" 'single'\nnewline\ttab 한글 \xF0\x9F\x9A\x80 <b>"
      ; {|{"key": [1, 2, 3]}|}
      ; String.make 10_000 'x'
      ]
    in
    List.iter
      (fun content ->
         Workspace.broadcast ~audience:Workspace_broadcast.System_record config
           ~from_agent:"claude" ~content
         |> Result.get_ok
         |> ignore)
      sent;
    let stored =
      Workspace.get_all_messages_raw config ~since_seq:0
      |> List.filter (fun (message : Masc_domain.message) ->
        String.equal message.msg_type "broadcast")
      |> List.sort (fun (a : Masc_domain.message) (b : Masc_domain.message) -> Int.compare a.seq b.seq)
    in
    Alcotest.(check (list string)) "content, in the order sent" sent
      (List.map (fun (message : Masc_domain.message) -> message.content) stored);
    Alcotest.(check int) "a sequence number each" (List.length sent)
      (List.length
         (List.sort_uniq Int.compare
            (List.map (fun (message : Masc_domain.message) -> message.seq) stored))))

let suites =
  [ ( "messages"
    , [ Alcotest.test_case "messages are stored as sent" `Quick
        test_messages_are_stored_as_sent
      ; Alcotest.test_case "lifecycle messages are typed" `Quick
        test_lifecycle_messages_are_typed
      ; Alcotest.test_case "broadcast replaces terminal task cache desync" `Quick
        test_broadcast_replaces_terminal_task_cache_desync
      ] )
  ]

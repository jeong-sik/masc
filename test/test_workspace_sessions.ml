open Masc
open Test_workspace_fixture

let test_binding_registers_the_agent () =
  with_test_env (fun config ->
    ignore (Workspace.bind_session config ~agent_name:"gemini" ~capabilities:[ "ocaml" ] ());
    match
      List.filter
        (fun (agent : Masc_domain.agent) -> String.equal agent.agent_type "gemini")
        (Workspace.get_agents_raw config)
    with
    | [ agent ] ->
      Alcotest.(check (list string)) "capabilities" [ "ocaml" ] agent.capabilities;
      Alcotest.(check bool) "in the state" true
        (List.mem agent.name (Workspace.read_state config).active_agents);
      Alcotest.(check bool) "bound" true
        (Workspace.is_agent_session_bound config ~agent_name:agent.name)
    | agents -> Alcotest.failf "expected one gemini, found %d" (List.length agents))

(* An agent that binds again is the same agent: its name, its session and the
   Task it holds stay, and only what the new bind says about it changes. *)
let test_binding_again_keeps_the_agent () =
  with_test_env (fun config ->
    let bind capabilities =
      ignore (Workspace.bind_session config ~agent_name:"gemini" ~capabilities ())
    in
    let gemini () =
      match
        List.filter
          (String.starts_with ~prefix:"gemini")
          (Workspace.read_state config).active_agents
      with
      | [ name ] -> name
      | names -> Alcotest.failf "expected one gemini, found %d" (List.length names)
    in
    let record name =
      match
        Workspace_utils_ops.read_agent config
          (Filename.concat (Workspace.agents_dir config) (name ^ ".json"))
      with
      | Ok agent -> agent
      | Error detail -> Alcotest.fail detail
    in
    bind [ "test" ];
    let name = gemini () in
    ignore (Masc_test_deps.add_task config ~title:"Held" ~priority:1 ~description:"");
    ignore (Workspace.claim_task_r config ~agent_name:name ~task_id:"task-001" ());
    let before = record name in
    Alcotest.(check bool) "the claim makes it busy" true
      (before.status = Masc_domain.Busy && before.current_task = Some "task-001");
    bind [ "updated" ];
    Alcotest.(check string) "one name" name (gemini ());
    let after = record name in
    Alcotest.(check bool) "the same record with the new capabilities" true
      (after = { before with capabilities = [ "updated" ]; last_seen = after.last_seen }))
;;

(* --- State Consistency Tests --- *)

(* --- Concurrency Simulation Tests --- *)

(* --- Recovery & Edge Condition Tests --- *)

(* --- Event Log Verification --- *)

(* ============================================================ *)
(* Heartbeat & Zombie Detection Tests                           *)
(* ============================================================ *)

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

(* ============================================================ *)
(* Reset & Cleanup Tests                                        *)
(* ============================================================ *)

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

let suites =
  [ ( "session"
    , [ Alcotest.test_case "binding registers the agent" `Quick
        test_binding_registers_the_agent
      ; Alcotest.test_case "binding again keeps the agent" `Quick
        test_binding_again_keeps_the_agent
      ; Alcotest.test_case "backend bootstrap preserves workspace state" `Quick test_workspace_bootstrap_preserves_backend_state
      ] )
  ; ( "reset"
    , [ Alcotest.test_case "preserves link targets and recreates nested writers" `Quick
        test_reset_preserves_link_targets_and_recreates_nested_writers
      ] )
  ]

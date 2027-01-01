open Alcotest
open Test_keeper_tool_dispatch_runtime_fixture

module KTE = Masc.Keeper_tool_execution
module KES = Masc.Keeper_tool_shared_runtime
module KTD = Masc.Keeper_tool_descriptor

module Workspace = Masc.Workspace
module Publication_availability =
  Masc.Keeper_publication_recovery_availability

let json_bool_field ~default field json =
  Yojson.Safe.Util.(member field json |> to_bool_option)
  |> Option.value ~default

let json_string_field ~default field json =
  Yojson.Safe.Util.(member field json |> to_string_option)
  |> Option.value ~default

let check_success_result label result =
  if not (String.equal "success" (outcome_label result.KTE.disposition))
  then
    fail
      (Printf.sprintf
         "%s expected success, got %s: %s"
         label
         (outcome_label result.KTE.disposition)
         result.KTE.raw_output);
  let json = Yojson.Safe.from_string result.KTE.raw_output in
  check bool (label ^ " ok") true (json_bool_field ~default:false "ok" json);
  json

(* A declaration closes its arguments unless it opts out, so a key the
   declaration does not name is refused before any handler runs. These two
   tools carried no flag and answered an undeclared key as if it had been
   read. *)
let check_undeclared_key_refused ~label ~key result =
  check string (label ^ " outcome") "failure" (outcome_label result.KTE.disposition);
  let json =
    match result.KTE.data with
    | Some data -> data
    | None -> fail (label ^ " refusal omitted typed data")
  in
  let error =
    Yojson.Safe.Util.(member "error" json |> to_string_option) |> Option.value ~default:""
  in
  check bool (label ^ " names unsupported fields") true
    (String_util.contains_substring error "unsupported field");
  check bool (label ^ " names " ^ key) true (String_util.contains_substring error key);
  json
;;

let test_tasks_list_refuses_an_undeclared_owner () =
  with_exec_fixture ~always_allow:true "keeper_tool_dispatch_tasks_list_undeclared_owner"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       ignore (Workspace.init config ~agent_name:None);
       ignore
         (Masc_test_deps.add_task config ~created_by:"dispatch-observation-test"
            ~title:"listed task" ~priority:3 ~description:"");
       let invoke input =
         execute_call_on_full_surface
           ~config ~meta ~publication_recovery ~ctx_work
           ~name:"keeper_tasks_list" ~input ()
       in
       let declared = invoke (`Assoc []) in
       check string "the call without the key lists tasks" "success"
         (outcome_label declared.KTE.disposition);
       let refused = invoke (`Assoc [ "owner", `String "someone-else" ]) in
       let json = check_undeclared_key_refused ~label:"keeper_tasks_list" ~key:"owner" refused in
       check bool "the refusal carries no task list" true
         (Yojson.Safe.Util.member "snapshot" json = `Null))
;;

let test_write_refuses_an_undeclared_mode () =
  with_exec_fixture ~always_allow:true "keeper_tool_dispatch_write_undeclared_mode"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let path = playground_file ~config ~meta "mode-target.txt" in
       let original = "original line\n" in
       write_file path original;
       let result =
         execute_call_on_full_surface
           ~config ~meta ~publication_recovery ~ctx_work
           ~name:"Write"
           ~input:
             (`Assoc
                [ "file_path", `String path
                ; "content", `String "appended line\n"
                ; "mode", `String "append"
                ])
           ()
       in
       ignore (check_undeclared_key_refused ~label:"Write" ~key:"mode" result);
       check string "the file keeps its content" original (read_file path))
;;

let test_public_read_rejects_unsupported_range_fields () =
  with_exec_fixture
    "keeper_tool_dispatch_runtime_read_rejects_range_fields"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let result =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ~name:"Read"
          ~input:
            (`Assoc
               [ "file_path", `String "lib/keeper/keeper_transition_audit.ml"
               ; "start_line", `Int 255
               ])
          ()
      in
      check string "runtime outcome" "failure"
        (outcome_label result.disposition);
      let json =
        match result.data with
        | Some data -> data
        | None -> fail "validation rejection omitted typed data"
      in
      let error =
        Yojson.Safe.Util.(member "error" json |> to_string_option)
        |> Option.value ~default:""
      in
      check bool "error mentions unsupported field" true
        (String_util.contains_substring error "unsupported field");
      check bool "error mentions start_line" true
        (String_util.contains_substring error "start_line");
      check string "validation source" "agent_core_tool_middleware"
        Yojson.Safe.Util.(member "validation" json |> to_string);
      check string "failure class" "policy_rejection"
        Yojson.Safe.Util.(member "failure_class" json |> to_string);
      check bool "dispatch does not add a tutor" true
        Yojson.Safe.Util.(member "tool_tutor" json = `Null);
      check bool "did not reach file runtime" false
        (match Yojson.Safe.Util.member "path_resolution" json with
         | `Assoc _ -> true
         | _ -> false))

let test_public_read_accepts_offset_without_enrichment () =
  with_exec_fixture
    ~require_sandbox:true
    "keeper_tool_dispatch_runtime_read_accepts_offset"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let playground = KES.keeper_default_write_root ~config ~meta in
      let file_path = Filename.concat playground "offset-window.txt" in
      mkdir_p playground;
      write_file file_path "one\ntwo\nthree\n";
      let result =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ~name:"Read"
          ~input:
            (`Assoc
               [ "file_path", `String "offset-window.txt"
               ; "offset", `Int 2
               ])
          ()
      in
      let json = check_success_result "offset Read" result in
      check string "offset is a 1-based line coordinate" "two\nthree\n"
        (json_string_field ~default:"" "content" json))

let test_board_runtime_rejects_unknown_route () =
  let meta = make_meta ~name:"keeper-board-runtime-guard" () in
  let raw =
    Masc.Keeper_tool_board_runtime.handle_board_tool
      ~meta
      ~result_projection:Tool_output.default_model_projection
      ~name:"masc_board_not_registered"
      ~args:(`Assoc [])
  in
  let json = Yojson.Safe.from_string raw in
  check string
    "unknown Board route is explicit"
    "unknown_board_tool"
    Yojson.Safe.Util.(member "error" json |> to_string)
;;

let test_execute_with_outcome_missing_file_is_failure () =
  with_exec_fixture ~require_sandbox:true "keeper_tool_dispatch_runtime_missing_file"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let repo_dir =
        Filename.concat
          (Filename.concat (KES.keeper_playground_root ~config ~meta) "repos")
          "masc-mcp"
      in
      mkdir_p (Filename.concat repo_dir ".git");
      let result =
        execute_call_on_full_surface
          ~config ~meta ~publication_recovery ~ctx_work
          ~name:"Read"
          ~input:(`Assoc [ ("file_path", `String "config/runtime.toml") ])
          ()
      in
      check string "missing file outcome" "failure"
        (outcome_label result.disposition);
      let json = Yojson.Safe.from_string result.raw_output in
      check string "input path preserved" "config/runtime.toml"
        Yojson.Safe.Util.(member "input_file_path" json |> to_string);
      check bool "raw error remains explicit" true
        (Yojson.Safe.Util.member "error" json <> `Null);
      check bool "no inferred path advice" true
        Yojson.Safe.Util.(member "path_resolution" json = `Null);
      check bool "no inferred repository list" true
        Yojson.Safe.Util.(member "available_repos" json = `Null))

(* The constitution tools reach their handler only if the name routes through
   the descriptor to Tool_constitution_write / Tool_constitution_remove. The
   constitution suites call the runtime functions directly, so that hop was
   carried by the exhaustive match alone: a descriptor pointed at the wrong
   handler still compiles. This drives it the way a keeper does, by name. *)
let test_constitution_tools_dispatch_by_name () =
  with_exec_fixture
    "keeper_tool_dispatch_runtime_constitution"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let run name input =
        execute_call_on_full_surface ~config ~meta
          ~publication_recovery ~ctx_work ~name ~input ()
      in
      let written =
        run "keeper_constitution_write"
          (`Assoc [ "text", `String "open before you record" ])
      in
      let written_json = check_success_result "keeper_constitution_write" written in
      let article_id = json_string_field ~default:"" "article_id" written_json in
      check bool "the write returns a minted article id" true
        (String.length article_id = 34);
      (* The handler wrote into this world, not somewhere else. *)
      let ledger =
        match
          Masc.World_constitution_store.load ~base_path:config.Workspace.base_path
            ~resolve_subject:(fun _ -> true)
        with
        | Ok ledger -> ledger
        | Error error ->
          fail (Masc.World_constitution_store.read_error_to_string error)
      in
      check int "the world holds the norm" 1
        (List.length ledger.Masc.World_constitution_store.articles);
      let removed =
        run "keeper_constitution_remove"
          (`Assoc [ "article_id", `String article_id ])
      in
      ignore (check_success_result "keeper_constitution_remove" removed);
      let after =
        match
          Masc.World_constitution_store.load ~base_path:config.Workspace.base_path
            ~resolve_subject:(fun _ -> true)
        with
        | Ok ledger -> ledger.Masc.World_constitution_store.articles
        | Error error ->
          fail (Masc.World_constitution_store.read_error_to_string error)
      in
      check int "taking it back empties the world" 0 (List.length after))
;;

(* A removal carries its digest both ways: the answer names what left, and
   the ledger line keeps why. *)
let test_constitution_remove_leaves_a_reasoned_digest () =
  with_exec_fixture
    "keeper_tool_dispatch_runtime_constitution_digest"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let run name input =
        execute_call_on_full_surface ~config ~meta
          ~publication_recovery ~ctx_work ~name ~input ()
      in
      let written =
        run "keeper_constitution_write"
          (`Assoc [ "text", `String "record the reason with the removal" ])
      in
      let written_json =
        check_success_result "keeper_constitution_write" written
      in
      let article_id =
        json_string_field ~default:"" "article_id" written_json
      in
      let removed =
        run "keeper_constitution_remove"
          (`Assoc
            [ "article_id", `String article_id
            ; "reason", `String "superseded by the board's new rule"
            ])
      in
      let removed_json =
        check_success_result "keeper_constitution_remove" removed
      in
      check string "the answer names what left"
        "record the reason with the removal"
        (json_string_field ~default:"" "removed_text" removed_json);
      check string "the answer echoes why"
        "superseded by the board's new rule"
        (json_string_field ~default:"" "reason" removed_json);
      let path =
        Masc.World_constitution_store.ledger_path
          ~base_path:config.Workspace.base_path
      in
      let lines = In_channel.with_open_text path In_channel.input_lines in
      (match List.rev lines with
      | [] -> fail "the ledger holds no line"
      | last :: _ -> (
        match
          Masc.World_constitution_wire.entry_of_json
            (Yojson.Safe.from_string last)
        with
        | Ok (Masc.World_constitution_types.Removed { reason; _ }) -> (
          match reason with
          | Some why ->
            check string "the ledger keeps why"
              "superseded by the board's new rule" why
          | None -> fail "the removal line carries no reason")
        | Ok (Masc.World_constitution_types.Added _) ->
          fail "the last ledger line is not the removal"
        | Ok (Masc.World_constitution_types.Replaced _) ->
          fail "the last ledger line is not the removal"
        | Error error ->
          fail (Masc.World_constitution_wire.decode_error_to_string error))))
;;

let test_constitution_history_is_visible_to_later_keeper () =
  with_exec_fixture "keeper_constitution_history_reader"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let run ~meta name input =
        execute_call_on_full_surface ~config ~meta
          ~publication_recovery ~ctx_work ~name ~input ()
        |> check_success_result name in
      let path = Masc.World_constitution_store.ledger_path ~base_path:config.Workspace.base_path in
      let empty = run ~meta "keeper_constitution_read" (`Assoc []) in
      check int "fresh world has no history" 0
        (List.length Yojson.Safe.Util.(empty |> member "entries" |> to_list));
      check bool "read does not create the ledger" false (Sys.file_exists path);
      let remove text reason =
        let written = run ~meta "keeper_constitution_write" (`Assoc ["text", `String text]) in
        let id = json_string_field ~default:"" "article_id" written in
        let args = ("article_id", `String id) :: (match reason with
          | None -> [] | Some reason -> ["reason", `String reason]) in
        ignore (run ~meta "keeper_constitution_remove" (`Assoc args));
        id in
      let first = remove "Retired norm from the earlier turn." (Some "Replaced by the board agreement.") in
      let second = remove "Another withdrawn norm." None in
      (* A broken ledger row must remain visible as a diagnostic to the reader,
         without concealing the successfully decoded moves around it. *)
      let out = open_out_gen [Open_wronly; Open_append] 0o600 path in
      Fun.protect ~finally:(fun () -> close_out_noerr out) (fun () -> output_string out "not-json\n");
      let before = In_channel.with_open_bin path In_channel.input_all in
      let later = {meta with name="later-reader"} in
      let history = run ~meta:later "keeper_constitution_read" (`Assoc []) in
      check int "withdrawn norms stay out of force" 0
        Yojson.Safe.Util.(history |> member "articles_held" |> to_int);
      let entries = Yojson.Safe.Util.(history |> member "entries" |> to_list) in
      let entries = List.map (fun json -> match Masc.World_constitution_wire.entry_of_json json with
        | Ok entry -> entry
        | Error error -> fail (Masc.World_constitution_wire.decode_error_to_string error)) entries in
      (match entries with
       | [Masc.World_constitution_types.Added old;
          Masc.World_constitution_types.Removed removed;
          Masc.World_constitution_types.Added another;
          Masc.World_constitution_types.Removed reasonless] ->
         check string "later reader sees the original norm" "Retired norm from the earlier turn." old.text;
         check string "removal joins its original norm" first
           (Masc.World_constitution_types.Article_id.to_string removed.id);
         check string "remover identity is retained" meta.name removed.by;
         check bool "removal time is retained" true (removed.at >= old.at);
         check (option string) "later reader sees why" (Some "Replaced by the board agreement.") removed.reason;
         check string "second original is retained" "Another withdrawn norm." another.text;
         check string "second removal is not coalesced" second
           (Masc.World_constitution_types.Article_id.to_string reasonless.id);
         check (option string) "absent reason is not invented" None reasonless.reason
       | _ -> fail "ordered write/remove history is missing");
      let unreadable = Yojson.Safe.Util.(history |> member "unreadable_ledger_lines" |> to_list) in
      check int "broken row remains observable" 1 (List.length unreadable);
      check int "diagnostic names the original line" 5
        Yojson.Safe.Util.(List.hd unreadable |> member "line" |> to_int);
      check string "history read never changes the ledger" before
        (In_channel.with_open_bin path In_channel.input_all);
      Unix.unlink path;
      Unix.mkdir path 0o700;
      let unavailable = execute_call_on_full_surface ~config ~meta:later
        ~publication_recovery ~ctx_work ~name:"keeper_constitution_read" ~input:(`Assoc []) () in
      (match unavailable.KTE.disposition with
       | Tool_result.Failed Tool_result.Runtime_failure -> ()
       | _ -> fail "unreadable ledger did not return a typed runtime failure"))
;;

let test_model_visible_local_tools_dispatch_to_runtime_handlers () =
  with_exec_fixture
    ~require_sandbox:true
    ~process:true
    ~always_allow:true
    "keeper_tool_dispatch_runtime_model_tools"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let playground = KES.keeper_default_write_root ~config ~meta in
      let visible_file_path = "model-visible.txt" in
      let file_path = Filename.concat playground visible_file_path in
      let run name input =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ?turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
          ~name
          ~input
          ()
      in
      let write_result =
        run
          "Write"
          (`Assoc
             [ "file_path", `String visible_file_path
             ; "content", `String "alpha\nbeta\n"
             ])
      in
      ignore (check_success_result "Write" write_result);
      check string "Write changed disk" "alpha\nbeta\n" (read_file file_path);
      let read_result =
        run
          "Read"
          (`Assoc
             [ "file_path", `String visible_file_path; "limit", `Int 4096 ])
      in
      let read_json = check_success_result "Read" read_result in
      check string "Read returns file content" "alpha\nbeta\n"
        (json_string_field ~default:"" "content" read_json);
      let edit_result =
        run
          "Edit"
          (`Assoc
             [ "file_path", `String visible_file_path
             ; "old_string", `String "alpha"
             ; "new_string", `String "gamma"
             ])
      in
      ignore (check_success_result "Edit" edit_result);
      check string "Edit changed disk" "gamma\nbeta\n" (read_file file_path);
      let grep_result =
        run
          "Grep"
          (`Assoc
             [ "pattern", `String "gamma"; "path", `String visible_file_path ])
      in
      let grep_json = check_success_result "Grep" grep_result in
      check string "Grep translates to rg op" "rg"
        (json_string_field ~default:"" "op" grep_json);
      check bool "Grep returns real match" true
        (String_util.contains_substring grep_result.raw_output visible_file_path);
      check bool "Grep match includes content" true
        (String_util.contains_substring grep_result.raw_output "gamma");
      let execute_result =
        run
          "Execute"
          (`Assoc
             [ "argv", `List [ `String "pwd" ]
             ; "cwd", `String playground
             ; "timeout_sec", `Float 5.0
             ])
      in
      let execute_json = check_success_result "Execute" execute_result in
      check bool "Execute used typed Shell IR" true
        (json_bool_field ~default:false "typed" execute_json);
      let observed_cwd =
        json_string_field ~default:"" "output" execute_json |> String.trim
      in
      check string "Execute ran in requested cwd"
        (Masc.Keeper_sandbox.container_root meta.name)
        observed_cwd;
      let execute_at cwd =
        run "Execute"
          (`Assoc [ "argv", `List [ `String "pwd" ]; "cwd", `String cwd ])
      in
      let roundtrip = execute_at observed_cwd |> check_success_result "Execute cwd roundtrip" in
      check string "the returned cwd can be used verbatim on the next call"
        observed_cwd
        (json_string_field ~default:"" "output" roundtrip |> String.trim);
      mkdir_p (Filename.concat playground "nested");
      let nested = Filename.concat observed_cwd "nested" in
      let nested_result = execute_at nested |> check_success_result "Execute nested visible cwd" in
      check string "a directory below the returned cwd stays in the sandbox" nested
        (json_string_field ~default:"" "output" nested_result |> String.trim);
      let outside = Filename.concat config.base_path "outside-cwd" in
      mkdir_p outside;
      Unix.symlink outside (Filename.concat playground "escape-link");
      List.iter
        (fun cwd ->
          let rejected = execute_at cwd in
          check string "visible cwd projection does not widen the sandbox"
            "cwd_outside_sandbox"
            (json_string_field ~default:"" "code" (parse_json rejected.raw_output)))
        [ Filename.concat (Filename.dirname observed_cwd) "outside-fixture-owner"
        ; Filename.concat observed_cwd "escape-link"
        ])

let test_grep_resolves_relative_path_against_cwd () =
  with_exec_fixture
    ~require_sandbox:true
    ~process:true
    ~always_allow:true
    "keeper_tool_dispatch_runtime_grep_cwd"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let playground = KES.keeper_default_write_root ~config ~meta in
      let sub_dir = "grep-cwd-sub" in
      let file_name = "grep-cwd-sample.txt" in
      mkdir_p (Filename.concat playground sub_dir);
      write_file (Filename.concat playground file_name) "root-token-alpha\n";
      write_file
        (Filename.concat (Filename.concat playground sub_dir) file_name)
        "sub-token-beta\n";
      let grep_result =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ?turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
          ~name:"Grep"
          ~input:
            (`Assoc
               [ "pattern", `String "token"
               ; "path", `String file_name
               ; "cwd", `String sub_dir
               ])
          ()
      in
      ignore (check_success_result "Grep with cwd" grep_result);
      check bool "Grep finds the file under cwd" true
        (String_util.contains_substring grep_result.raw_output "sub-token-beta");
      check bool "Grep does not read the same name at the workspace root" false
        (String_util.contains_substring grep_result.raw_output "root-token-alpha"))

let claim_contract id : Masc_domain.task_contract =
  { completion_contract = [ id ^ "-render"; id ^ "-navigate" ]
  ; required_evidence = [ id ^ "-screen" ]
  ; verify_gate_evidence = [ id ^ "-log"; id ^ "-screen" ]
  ; inspect_gate_evidence = [ id ^ "-inspect" ]
  }
;;

let check_claim_requirements id claimed_task =
  let requirements = Yojson.Safe.Util.member "completion_requirements" claimed_task in
  let strings field =
    Yojson.Safe.Util.(member field requirements |> to_list |> List.map to_string)
  in
  check (list string) "the selected task's criteria in author order"
    [ id ^ "-render"; id ^ "-navigate" ] (strings "completion_contract");
  check (list string) "evidence for verification, excluding inspection"
    [ id ^ "-log"; id ^ "-screen" ] (strings "required_artifacts")
;;

(* Follow the link the Keeper actually receives, including its selection
   and projection, while the queue holds other work. *)
let read_claim_detail ~config ~meta ~publication_recovery ~ctx_work lookup =
  let open Yojson.Safe.Util in
  let name = member "tool" lookup |> to_string in
  let input = member "arguments" lookup in
  let result =
    execute_call_on_full_surface ~config ~meta ~publication_recovery ~ctx_work
      ~name ~input ()
  in
  check string "the returned lookup succeeds" "success" (outcome_label result.disposition);
  match Yojson.Safe.from_string result.raw_output |> member "snapshot" |> to_list with
  | [ row ] -> row
  | _ -> fail "the lookup must retrieve only the claimed Task"
;;

let test_keeper_task_claim_accepts_specific_task_id () =
  with_exec_fixture "keeper_tool_dispatch_specific_task_claim"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      ignore (Workspace.init config ~agent_name:(Some meta.name));
      ignore
        (Masc_test_deps.add_task ~contract:(claim_contract "other")
           config ~title:"higher priority task" ~priority:1
           ~description:"should not be claimed by explicit task_id");
      ignore
        (Masc_test_deps.add_task ~contract:(claim_contract "chosen")
           config ~title:"requested task" ~priority:3
           ~description:"must be claimed by explicit task_id");
      let result =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ~name:"keeper_task_claim"
          ~input:(`Assoc [ "task_id", `String "task-002" ])
          ()
      in
      check string "specific claim outcome" "success" (outcome_label result.disposition);
      let json = Yojson.Safe.from_string result.raw_output in
      let claimed_task = Yojson.Safe.Util.member "claimed_task" json in
      check string "claimed requested task" "task-002"
        Yojson.Safe.Util.(member "task_id" claimed_task |> to_string);
      check_claim_requirements "chosen" claimed_task;
      let full =
        read_claim_detail ~config ~meta ~publication_recovery ~ctx_work
          (Yojson.Safe.Util.member "description_lookup" claimed_task)
      in
      check string "the author's background is available separately from the criteria"
        "must be claimed by explicit task_id"
        Yojson.Safe.Util.(member "description" full |> to_string);
      let tasks = Workspace.get_tasks_raw config in
      let task_status task_id =
        match
          List.find_opt
            (fun (task : Masc_domain.task) -> String.equal task.id task_id)
            tasks
        with
        | None -> fail (Printf.sprintf "missing %s" task_id)
        | Some task -> task.Masc_domain.task_status
      in
      (match task_status "task-001" with
       | Masc_domain.Todo -> ()
       | _ -> fail "higher priority task should remain todo");
      match task_status "task-002" with
      | Masc_domain.Claimed { assignee; _ }
      | Masc_domain.InProgress { assignee; _ } ->
        check string "assignee" meta.name assignee
      | _ -> fail "requested task should be claimed or auto-started")

let test_keeper_task_claim_explicit_unclaimable_rejects_without_auto_claim () =
  with_exec_fixture "keeper_tool_dispatch_unclaimable_task_claim"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      ignore (Workspace.init config ~agent_name:(Some meta.name));
      ignore
        (Masc_test_deps.add_task config ~title:"higher priority unclaimed task" ~priority:1
           ~description:"must stay todo when an explicit claim is rejected");
      ignore
        (Masc_test_deps.add_task config ~title:"already claimed task" ~priority:3
           ~description:"owned by another keeper");
      ignore
        (Masc_test_deps.add_task config ~title:"pending verification task" ~priority:3
           ~description:"awaiting verdict");
      (match Workspace.claim_task_r config ~agent_name:"other-keeper" ~task_id:"task-002" () with
       | Ok _ -> ()
       | Error err -> fail (Masc_domain.masc_error_to_string err));
      let backlog = Workspace_backlog.read_backlog_r config |> Result.get_ok in
      let updated_tasks =
        List.map
          (fun (task : Masc_domain.task) ->
             if String.equal task.id "task-003"
             then
               { task with
                 task_status =
                   Masc_domain.AwaitingVerification
                     { assignee = "other-keeper"
                     ; started_at = "2026-11-22T00:00:00Z"
                     ; submitted_at = "2026-11-22T00:01:00Z"
                     ; verification_id = "vrf-test-003"
                     }
               }
             else task)
          backlog.tasks
      in
      Workspace_backlog.write_backlog config { backlog with tasks = updated_tasks };
      let task_status task_id =
        match
          List.find_opt
            (fun (task : Masc_domain.task) -> String.equal task.id task_id)
            (Workspace.get_tasks_raw config)
        with
        | None -> fail (Printf.sprintf "missing %s" task_id)
        | Some task -> task.Masc_domain.task_status
      in
      let check_todo label =
        match task_status "task-001" with
        | Masc_domain.Todo -> ()
        | _ -> fail (Printf.sprintf "%s: P1 task-001 was silently auto-claimed" label)
      in
      let run_claim input =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ~name:"keeper_task_claim"
          ~input
          ()
      in
      List.iter
        (fun (label, input, expected_class) ->
           let result = run_claim input in
           (match result.disposition with
            | Tool_result.Failed actual when actual = expected_class -> ()
            | Tool_result.Failed other ->
              failf
                "%s: expected %s, got %s (%s)"
                label
                (Tool_result.tool_failure_class_to_string expected_class)
                (Tool_result.tool_failure_class_to_string other)
                result.raw_output
            | Tool_result.Completed () | Tool_result.Deferred () ->
              failf "%s: expected typed rejection, got %s" label result.raw_output);
           check_todo label)
        [ "already claimed task_id", `Assoc [ "task_id", `String "task-002" ], Tool_result.Workflow_rejection
        ; "unknown task_id", `Assoc [ "task_id", `String "task-999" ], Tool_result.Workflow_rejection
        ; "awaiting_verification task_id", `Assoc [ "task_id", `String "task-003" ], Tool_result.Workflow_rejection
        ; "whitespace-only task_id", `Assoc [ "task_id", `String "   " ], Tool_result.Workflow_rejection
        ; "unsupported alias field", `Assoc [ "task", `String "task-002" ], Tool_result.Policy_rejection
        ])

let test_keeper_task_claim_omitted_task_id_auto_claims_highest_priority () =
  with_exec_fixture "keeper_tool_dispatch_auto_task_claim"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      ignore (Workspace.init config ~agent_name:(Some meta.name));
      ignore
        (Masc_test_deps.add_task ~contract:(claim_contract "first")
           config ~title:"higher priority task" ~priority:1
           ~description:"must be auto-claimed when task_id is omitted");
      ignore
        (Masc_test_deps.add_task config ~title:"lower priority task" ~priority:3
           ~description:"must remain todo");
      let result =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ~name:"keeper_task_claim"
          ~input:(`Assoc [])
          ()
      in
      check string "auto-claim outcome" "success" (outcome_label result.disposition);
      let json = Yojson.Safe.from_string result.raw_output in
      let claimed_task = Yojson.Safe.Util.member "claimed_task" json in
      check string "auto-claimed highest priority task" "task-001"
        Yojson.Safe.Util.(member "task_id" claimed_task |> to_string);
      check_claim_requirements "first" claimed_task;
      let tasks = Workspace.get_tasks_raw config in
      let task_status task_id =
        match
          List.find_opt
            (fun (task : Masc_domain.task) -> String.equal task.id task_id)
            tasks
        with
        | None -> fail (Printf.sprintf "missing %s" task_id)
        | Some task -> task.Masc_domain.task_status
      in
      (match task_status "task-001" with
       | Masc_domain.Claimed { assignee; _ }
       | Masc_domain.InProgress { assignee; _ } ->
         check string "assignee" meta.name assignee
       | _ -> fail "highest priority task should be auto-claimed");
      match task_status "task-002" with
      | Masc_domain.Todo -> ()
      | _ -> fail "lower priority task should remain todo")

let test_claim_preserves_the_receipt_when_requirements_do_not_fit () =
  with_exec_fixture "claim_requirements"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      ignore (Workspace.init config ~agent_name:(Some meta.name));
      let criterion = String.make Common.max_tool_result_wire_bytes 'z' in
      let contract = { (claim_contract "large") with completion_contract = [ criterion ] } in
      let call input =
        let result =
          execute_call_on_full_surface ~config ~meta ~publication_recovery ~ctx_work
            ~name:"keeper_task_claim" ~input ()
        in
        check string "claim succeeds" "success" (outcome_label result.disposition);
        check bool "receipt fits the inline transport" true
          (String.length result.raw_output <= Common.max_tool_result_wire_bytes);
        Yojson.Safe.from_string result.raw_output
      in
      let claim ?contract ~description title =
        let task = Masc_test_deps.add_task ?contract config ~title ~priority:1 ~description in
        let json = call (`Assoc [ "task_id", `String task.task_id ]) in
        let open Yojson.Safe.Util in
        let claimed = member "claimed_task" json in
        check string "the claim id stays inline" task.task_id (member "task_id" claimed |> to_string);
        check bool "no partial requirements" true (member "completion_requirements" claimed = `Null);
        member "details_omitted" claimed |> to_bool_option,
        member "description" claimed |> to_string_option
      in
      let detail = pair (option bool) (option string) in
      check detail "a description stays descriptive without a contract"
        (None, Some "compare both layouts")
        (claim ~description:"compare both layouts" "no contract");
      check detail "a large contract has an explicit lookup signal"
        (Some true, None) (claim ~contract ~description:"separate" "large contract");
      check detail "a large description also leaves the receipt inline"
        (Some true, None) (claim ~description:criterion "long description");
      (* One copy fits a full read. The automatic claim repeats the title
         in the confirmation message as well as in the task row. *)
      let title = String.make (Common.max_tool_result_wire_bytes / 2) 't' in
      let task = Masc_test_deps.add_task config ~title ~priority:1 ~description:"compare" in
      Masc_test_deps.link_task_to_goal config ~goal_id:"goal-layout" ~task_id:task.task_id;
      let receipt = call (`Assoc []) in
      let open Yojson.Safe.Util in
      let row = member "claimed_task" receipt in
      let id = member "task_id" row |> to_string in
      check string "auto-claim returns the selected task" task.task_id id;
      check (list string) "the linked Goal survives" [ "goal-layout" ]
        (member "goal_ids" row |> to_list |> List.map to_string);
      check bool "details are available by id" true (member "details_omitted" row |> to_bool);
      let full =
        read_claim_detail ~config ~meta ~publication_recovery ~ctx_work
          (member "details_lookup" row)
      in
      check string "the original title is retrievable" title (member "title" full |> to_string);
      check string "the original scope is retrievable" "compare"
        (member "description" full |> to_string))
;;

(* A name no descriptor offers the model is outside every surface. The answer
   says so in one typed error and guesses nothing. *)
let test_unknown_tool_returns_exact_error () =
  with_exec_fixture "keeper_tool_dispatch_runtime_unknown_tool"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let result =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ~name:"Glob"
          ~input:(`Assoc [ "pattern", `String "*.ml" ])
          ()
      in
      check string "runtime outcome" "failure" (outcome_label result.disposition);
      check bool "an unknown name is a policy rejection" true
        (result.disposition = Tool_result.Failed Tool_result.Policy_rejection);
      let json = Yojson.Safe.from_string result.raw_output in
      check string "exact unknown tool error" "tool_outside_frozen_capability_surface"
        Yojson.Safe.Util.(member "error" json |> to_string);
      check string "an unknown name has no inventory row" "outside_tool_surface"
        Yojson.Safe.Util.(member "availability" json |> to_string);
      check string "requested tool preserved" "Glob"
        Yojson.Safe.Util.(member "tool" json |> to_string);
      check bool "no guessed suggestions" true
        Yojson.Safe.Util.(member "did_you_mean" json = `Null);
      check bool "no tutor" true
        Yojson.Safe.Util.(member "tool_tutor" json = `Null))

let test_model_visible_web_search_dispatches_to_misc_runtime () =
  with_exec_fixture ~always_allow:true "keeper_tool_dispatch_web_search"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      Masc.Tool_misc.with_web_search_simulation_for_test
        ~outcomes:
          [
            ("brave", `Error "offline");
            ( "searxng",
              `Hits
                [
                  ( "OCaml Eio runtime",
                    "https://example.com/eio",
                    "Fiber <b>runtime</b> evidence" );
                ] );
          ]
        (fun () ->
          let result =
            execute_call_on_full_surface
              ~config
              ~meta
              ~publication_recovery
              ~ctx_work
              ~name:"WebSearch"
              ~input:
                (`Assoc
                  [
                    ("query", `String "ocaml eio runtime test");
                    ("limit", `Int 3);
                  ])
              ()
          in
          check string "web search outcome" "success"
            (outcome_label result.disposition);
          let json = parse_json result.raw_output in
          let result_json = Yojson.Safe.Util.member "result" json in
          check string "status" "ok"
            Yojson.Safe.Util.(member "status" json |> to_string);
          check string "query preserved" "ocaml eio runtime test"
            Yojson.Safe.Util.(member "query" result_json |> to_string);
          check string "fallback provider selected" "searxng"
            Yojson.Safe.Util.(member "engine" result_json |> to_string);
          check string "simulated provider url" "test://searxng"
            Yojson.Safe.Util.(member "search_url" result_json |> to_string);
          check int "result count" 1
            Yojson.Safe.Util.(member "result_count" result_json |> to_int);
          match Yojson.Safe.Util.(member "results" result_json |> to_list) with
          | [ hit ] ->
            check string "hit title" "OCaml Eio runtime"
              Yojson.Safe.Util.(member "title" hit |> to_string);
            check string "snippet cleaned" "Fiber runtime evidence"
              Yojson.Safe.Util.(member "snippet" hit |> to_string)
          | _ -> fail "expected one web search hit"))

let test_model_visible_web_fetch_dispatches_to_misc_runtime () =
  with_exec_fixture ~always_allow:true "keeper_tool_dispatch_web_fetch"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let requested_url = "https://example.com/model-web-fetch" in
      let html =
        {|
<!doctype html>
<html>
  <head>
    <title>Alias Title &amp; More</title>
    <meta name="description" content="Alias description &amp; detail">
  </head>
  <body>
    <h1>Alias Fetch</h1>
    <p>Body <b>content</b> &amp; proof.</p>
  </body>
</html>|}
      in
      Masc.Tool_misc.with_web_fetch_http_get_for_test
        (fun ~timeout_sec ~headers ~max_response_bytes url ->
          check int "timeout forwarded" 7 timeout_sec;
          check int "max response bytes forwarded" 2_000_000 max_response_bytes;
          check string "url forwarded" requested_url url;
          check bool "user agent header present" true
            (List.exists
               (fun (key, value) ->
                 String.equal key "User-Agent"
                 && String_util.contains_substring value "MASC-FetchWeb")
               headers);
          Ok (Some 200, html))
        (fun () ->
          let result =
            execute_call_on_full_surface
              ~config
              ~meta
              ~publication_recovery
              ~ctx_work
              ~name:"WebFetch"
              ~input:
                (`Assoc
                  [
                    ("url", `String requested_url);
                    ("timeout", `Int 7);
                    ("extractMode", `String "markdown");
                    ("maxChars", `Int 200);
                  ])
              ()
          in
          check string "web fetch alias outcome" "success"
            (outcome_label result.disposition);
          let json = parse_json result.raw_output in
          check string "status" "ok"
            Yojson.Safe.Util.(member "status" json |> to_string);
          check string "url" requested_url
            Yojson.Safe.Util.(member "url" json |> to_string);
          check int "http status" 200
            Yojson.Safe.Util.(member "http_status" json |> to_int);
          check string "extract mode" "markdown"
            Yojson.Safe.Util.(member "extract_mode" json |> to_string);
          check bool "not truncated" false
            Yojson.Safe.Util.(member "truncated" json |> to_bool);
          check string "title" "Alias Title & More"
            Yojson.Safe.Util.(member "title" json |> to_string);
          check string "description" "Alias description & detail"
            Yojson.Safe.Util.(member "description" json |> to_string);
          check bool "heading rendered as markdown" true
            (String_util.contains_substring
               Yojson.Safe.Util.(member "text" json |> to_string)
               "# Alias Fetch");
          check bool "body text cleaned" true
            (String_util.contains_substring
               Yojson.Safe.Util.(member "text" json |> to_string)
               "Body content & proof.")))

(* The agent-core lane builds its bundle from the descriptor registry, and the
   ask tools had none: a Keeper running in-process could not see masc_ask, and
   a call under that name died as unknown_tool. The descriptor projects the
   name; this proves the rest of the lane -- dispatch, the store's registered-
   Keeper guard, and the durable row -- carries it. *)
let test_model_visible_masc_ask_records_the_question () =
  with_exec_fixture "keeper_tool_dispatch_masc_ask"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let result =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ~name:"masc_ask"
          ~input:
            (`Assoc
              [ ( "questions"
                , `List
                    [ `Assoc
                        [ "header", `String "deploy"
                        ; "prompt", `String "Roll forward or roll back?"
                        ; "mode", `String "single"
                        ; ( "choices"
                          , `List
                              [ `Assoc [ "label", `String "roll forward" ]
                              ; `Assoc [ "label", `String "roll back" ]
                              ] )
                        ]
                    ; `Assoc
                        [ "header", `String "announce"
                        ; "prompt", `String "Who should hear about it first?"
                        ; "mode", `String "single"
                        ; "free_text", `Bool true
                        ]
                    ] )
              ; "context", `String "the release window closes tonight"
              ])
          ()
      in
      check string "masc_ask outcome" "success" (outcome_label result.disposition);
      let json = parse_json result.raw_output in
      check string "recorded under the asking keeper" meta.name
        Yojson.Safe.Util.(member "keeper_name" json |> to_string);
      check int "the reply says one ask is open" 1
        Yojson.Safe.Util.(member "open_count" json |> to_int);
      match
        Masc.Keeper_ask_store.rows ~base_path:config.base_path ~keeper_name:meta.name
      with
      | [ _, (ask, resolution) ] ->
        check string "the store row names the keeper" meta.name
          ask.Masc.Keeper_ask.keeper_name;
        check bool "the row is still open" true
          (resolution = Masc.Keeper_ask.Open);
        (* The call named no ids. The handler numbers questions and choices
           by position, so an answer still has an id to name. *)
        check (list string) "questions are numbered by position" [ "q1"; "q2" ]
          (List.map
             (fun (q : Masc.Keeper_ask.question) -> q.Masc.Keeper_ask.question_id)
             ask.Masc.Keeper_ask.questions);
        check (list (list string)) "choices are numbered by position within their question"
          [ [ "c1"; "c2" ]; [] ]
          (List.map
             (fun (q : Masc.Keeper_ask.question) ->
               List.map
                 (fun (c : Masc.Keeper_ask.choice) -> c.Masc.Keeper_ask.choice_id)
                 q.Masc.Keeper_ask.choices)
             ask.Masc.Keeper_ask.questions)
      | _ -> fail "expected exactly one recorded ask")

let test_public_masc_web_fetch_rejects_localhost_after_gate () =
  with_exec_fixture
    ~always_allow:true
    "keeper_tool_dispatch_web_fetch_reaches_localhost"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let fetch_calls = ref 0 in
      Masc.Tool_misc.with_web_fetch_http_get_for_test
        (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ url ->
          incr fetch_calls;
          check string "local url forwarded" "http://127.0.0.1:8935/health" url;
          Ok (Some 200, "healthy"))
        (fun () ->
          let result =
            execute_call_on_full_surface
              ~config
              ~meta
              ~publication_recovery
              ~ctx_work
              ~name:"WebFetch"
              ~input:(`Assoc [ ("url", `String "http://127.0.0.1:8935/health") ])
              ()
          in
          check string "web fetch local outcome" "failure"
            (outcome_label result.disposition);
          check bool
            "localhost rejection is a workflow error"
            true
            (result.disposition = Tool_result.Failed Tool_result.Workflow_rejection);
          check bool
            "localhost rejection names the loopback boundary"
            true
            (String_util.contains_substring result.raw_output "loopback address");
          check int "localhost never reaches HTTP" 0 !fetch_calls))

let workflow_rejection_message =
  "Invalid task state: Self-approval not allowed: verifier must be a different agent"

let test_tool_result_does_not_infer_task_fsm_rejections_from_message () =
  let result =
    Tool_result.error
      ~failure_class:Tool_result.Runtime_failure
      ~tool_name:"masc_transition"
      ~start_time:(Tool_timing.start ())
      workflow_rejection_message
  in
  match (Tool_result.failure_class result) with
  | Some Tool_result.Runtime_failure -> ()
  | Some cls ->
    fail
      (Printf.sprintf
         "expected runtime_failure, got %s"
         (Tool_result.tool_failure_class_to_string cls))
  | None -> fail "expected failure_class"

(* The parser tests below assert the Execute parser's own wording, which the
   closed Execute schema would pre-empt on a model-name call. They enter at the
   descriptor entry, which takes its input as given. *)
let execute_descriptor () =
  match KTD.find_public "Execute" with
  | Some descriptor -> descriptor
  | None -> fail "Execute descriptor missing"

let execute_descriptor_raw
      ~config ~meta ~publication_recovery ~ctx_work ~descriptor ~input
  =
  let result =
    execute_descriptor_on_full_surface
      ~config ~meta ~publication_recovery ~ctx_work ~descriptor ~input ()
  in
  result.KTE.raw_output

let test_tool_execute_raw_cmd_requires_typed_shell_ir () =
  with_exec_fixture "tool_execute_raw_cmd_requires_typed_shell_ir"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let input =
        `Assoc
          [ ( "cmd"
            , `String "cat .masc/state/backlog.json 2>/dev/null | head -5" )
          ]
      in
      let run () =
        execute_descriptor_raw ~config ~meta ~publication_recovery ~ctx_work
          ~descriptor:(execute_descriptor ()) ~input
      in
      let outputs = List.init 4 (fun _ -> run ()) in
      List.iter
        (fun raw ->
           let json = Yojson.Safe.from_string raw in
           check string "cmd is refused by the parser, which lists command"
             "$.cmd is not a supported typed Execute field; accepted: argv, \
              command, shell, cwd, timeout_sec, intent, run_in_background, endpoint, \
              stdin_result"
             Yojson.Safe.Util.(member "error" json |> to_string);
           check bool "typed marker" true
             Yojson.Safe.Util.(member "typed" json |> to_bool))
        outputs;
      match outputs with
      | first :: rest ->
        List.iter (check string "repeated failures stay byte-identical" first) rest
      | [] -> fail "expected dispatch outputs")

(* task-777: #29813 advertised the shell form in the schema while a key
   pre-check in the dispatch refused any call that used it. The admission is
   the parser now, so a schema-conformant command call must reach execution. *)
let test_tool_execute_command_form_is_admitted_and_runs () =
  with_exec_fixture
    ~require_sandbox:true
    ~process:true
    ~always_allow:true
    "tool_execute_command_form_runs"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let input =
        `Assoc [ "command", `String "printf begin- && printf end" ]
      in
      let raw =
        (execute_call_on_full_surface
           ~config ~meta ~publication_recovery ~ctx_work
           ?turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
           ~name:"Execute" ~input ())
          .KTE.raw_output
      in
      let json = Yojson.Safe.from_string raw in
      check bool "command form executes" true
        Yojson.Safe.Util.(member "ok" json |> to_bool);
      check string "the and-chain ran both commands" "begin-end"
        Yojson.Safe.Util.(member "output" json |> to_string))

let test_tool_execute_empty_input_names_both_forms () =
  with_exec_fixture "tool_execute_empty_input_names_forms"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let raw =
        execute_descriptor_raw ~config ~meta ~publication_recovery ~ctx_work
          ~descriptor:(execute_descriptor ()) ~input:(`Assoc [])
      in
      let json = Yojson.Safe.from_string raw in
      check string "no-source refusal names every form"
        "$.argv or $.command is required"
        Yojson.Safe.Util.(member "error" json |> to_string))

let keeper_delegate_descriptor () =
  match KTD.descriptors_for_internal "masc_keeper_delegate" with
  | [ descriptor ] -> descriptor
  | _ -> fail "masc_keeper_delegate descriptor missing"

let test_agent_core_handler_threads_eio_context_to_keeper_dispatch () =
  let dir = temp_dir "agent-core-handler-eio-context" in
  Fun.protect
    ~finally:(fun () -> cleanup_dir dir)
    (fun () ->
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      let net = Eio.Stdenv.net env in
      let clock = Eio.Stdenv.clock env in
      let mono_clock = Eio.Stdenv.mono_clock env in
      Eio.Switch.run @@ fun root_sw ->
      Eio_context.with_test_env ~net ~clock ~mono_clock ~sw:root_sw @@ fun () ->
      Eio.Switch.run @@ fun turn_sw ->
      Eio_context.with_turn_switch turn_sw @@ fun () ->
      let config = Workspace.default_config dir in
      let meta = make_meta () in
      create_keeper_meta_exn ~sw:root_sw ~config meta;
      ignore (Masc.Keeper_registry.For_testing.register ~base_path:config.base_path meta.name meta);
      Masc_test_deps.with_publication_recovery_registry
        ~sw:root_sw
        ~fs:(Eio.Stdenv.fs env)
        ~registry_root:dir
        (fun publication_recovery_registry ->
      let publication_recovery =
        { Publication_availability.provider =
            Publication_availability.constant
              (Publication_availability.Available
                 publication_recovery_registry)
        ; keeper_name = meta.name
        }
      in
      let previous_dispatch = !(Masc.Keeper_dispatch_ref.dispatch) in
      let saw_turn_sw = Atomic.make false in
      let saw_clock = Atomic.make false in
      let saw_provider = Atomic.make false in
      let delegated_data =
        `Assoc [ "run_ref", `Assoc [ "run_id", `String "test-run" ] ]
      in
      Fun.protect
        ~finally:(fun () ->
          Masc.Keeper_dispatch_ref.dispatch := previous_dispatch;
          Masc.Keeper_registry.For_testing.unregister ~base_path:config.base_path meta.name)
        (fun () ->
          Masc.Keeper_dispatch_ref.dispatch :=
            (fun ~config:_ ~caller:_
                 ~publication_recovery_provider:observed_provider
                 ?sw ?clock ?proc_mgr:_ ?net:_ ?mcp_session_id:_
                 ?authorize_external_effect:_
                 ~name ~args:_ () ->
              check string "keeper dispatch tool" "masc_keeper_delegate" name;
              Atomic.set saw_turn_sw
                (match sw with Some sw -> sw == turn_sw | None -> false);
              Atomic.set saw_clock (Option.is_some clock);
              Atomic.set saw_provider
                (observed_provider == publication_recovery.provider);
              Some
                (Tool_result.make_ok
                   ~tool_name:name
                   ~start_time:(Tool_timing.start ())
                   ~data:delegated_data
                   ()));
          let handler =
            Masc.Keeper_tools_agent_core_handler.make_keeper_tool_handler ~principal:None
              ~release_post:no_answer_cable
              ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
              ~name:"masc_keeper_delegate"
              ~descriptor:(keeper_delegate_descriptor ())
              ~model_name:"masc_keeper_delegate"
              ~input_schema:(keeper_delegate_descriptor ()).KTD.input_schema
              ~config
              ~meta
              ~publication_recovery
              ~ctx_snapshot:(make_ctx ())
              ~keeper_turn_id:(fun () -> None)
              ()
          in
          let result =
            handler
              (`Assoc
                [ "target", `String "keeper-target"
                ; "prompt", `String "hello"
                ])
          in
          check bool "handler succeeds" true (Tool_result.is_success result);
          check
            (testable Yojson.Safe.pp Yojson.Safe.equal)
            "handler preserves producer data without a second outcome envelope"
            delegated_data
            (Tool_result.data result);
          check bool "turn switch reaches keeper dispatch" true (Atomic.get saw_turn_sw);
          check bool "clock reaches keeper dispatch" true (Atomic.get saw_clock);
          check bool "live provider reaches keeper dispatch" true
            (Atomic.get saw_provider))))

(* A handler is built with the bundle, before the turn fills the context the
   tool-call ledger reads its keeper turn from, so it asks for the keeper
   turn when a call runs and broadcasts the call under that turn. A call
   refused at input validation broadcasts too, which makes it the shortest
   run through the handler. *)
let test_agent_core_handler_broadcasts_the_keeper_turn_asked_per_call () =
  let dir = temp_dir "agent-core-handler-keeper-turn" in
  Fun.protect
    ~finally:(fun () -> cleanup_dir dir)
    (fun () ->
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      let config = Workspace.default_config dir in
      let meta = make_meta () in
      let keeper_turn_id = ref None in
      let handler =
        Masc.Keeper_tools_agent_core_handler.make_keeper_tool_handler ~principal:None
          ~release_post:no_answer_cable
          ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
          ~name:"test_keeper_turn_probe"
          ~input_schema:
            (`Assoc
              [ "type", `String "object"
              ; "properties", `Assoc [ "x", `Assoc [ "type", `String "string" ] ]
              ; "required", `List [ `String "x" ]
              ])
          ~config
          ~meta
          ~publication_recovery:
            { Publication_availability.provider =
                Publication_availability.non_runtime_provider
            ; keeper_name = meta.name
            }
          ~ctx_snapshot:(make_ctx ())
          ~keeper_turn_id:(fun () -> !keeper_turn_id)
          ()
      in
      keeper_turn_id := Some 2275;
      let before = Masc.Sse.current_id () in
      let result = handler (`Assoc []) in
      check bool "the call is refused at validation" false (Tool_result.is_success result);
      let broadcast_turns =
        Masc.Sse.get_events_after_for_test before
        |> List.filter_map (fun (delivery : Masc.Sse.delivery) ->
          match delivery.payload with
          | `Assoc fields
            when List.assoc_opt "type" fields = Some (`String "keeper_tool_call") ->
            Some (List.assoc_opt "keeper_turn_id" fields)
          | _ -> None)
      in
      check bool "one broadcast, under the turn asked when the call ran" true
        (broadcast_turns = [ Some (`Int 2275) ]))

let workflow_rejection_probe_tool = "test_keeper_workflow_rejection_probe"

let register_workflow_rejection_probe () =
  register_probe workflow_rejection_probe_tool (fun ~name ~args:_ ->
      Tool_result.error
        ~failure_class:Tool_result.Workflow_rejection
        ~tool_name:name
        ~start_time:(Tool_timing.start ())
        workflow_rejection_message)

let register_typed_outcome_probe name make_result =
  register_probe name (fun ~name ~args:_ -> make_result name)
;;

(* The registered backend keeps the producer's typed outcome. Wiki tools
   reach their handlers through it. *)
let execute_registered_probe ~fixture ~name ~make_result =
  register_typed_outcome_probe name make_result;
  with_exec_fixture fixture
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work:_ ->
    match
      Masc.Keeper_tool_registered_runtime.handle_registered_tool_with_outcome
        ~config
        ~keeper_name:meta.name
        ~name
        ~args:(`Assoc [])
    with
    | Some execution -> execution
    | None -> fail ("registered probe " ^ name ^ " did not dispatch"))
;;

let test_success_payload_with_error_data_stays_success () =
  let raw = {|{"ok":true,"error":"diagnostic data only"}|} in
  let result =
    execute_registered_probe
      ~fixture:"keeper_typed_success_error_data"
      ~name:"test_keeper_typed_success_error_data"
      ~make_result:(fun name ->
        Tool_result.make_ok
          ~tool_name:name
          ~start_time:(Tool_timing.start ())
          ~data:(`String raw)
          ())
  in
  check string "producer success remains success" "success"
    (outcome_label result.disposition);
  check string "opaque success payload preserved" raw result.raw_output
;;

let test_malformed_json_looking_success_stays_success () =
  let raw = {|{"unterminated|} in
  let result =
    execute_registered_probe
      ~fixture:"keeper_typed_success_malformed_payload"
      ~name:"test_keeper_typed_success_malformed_payload"
      ~make_result:(fun name ->
        Tool_result.make_ok
          ~tool_name:name
          ~start_time:(Tool_timing.start ())
          ~data:(`String raw)
          ())
  in
  check string "producer success ignores payload syntax" "success"
    (outcome_label result.disposition);
  check string "malformed-looking payload preserved" raw result.raw_output
;;

let test_only_typed_producer_failure_is_failure () =
  let raw = {|{"ok":true,"result":"looks successful"}|} in
  let result =
    execute_registered_probe
      ~fixture:"keeper_typed_failure_success_payload"
      ~name:"test_keeper_typed_failure_success_payload"
      ~make_result:(fun name ->
        Tool_result.make_err
          ~tool_name:name
          ~class_:Tool_result.Workflow_rejection
          ~start_time:(Tool_timing.start ())
          ~data:(`String raw)
          raw)
  in
  check string "producer failure remains failure" "failure"
    (outcome_label result.disposition);
  check string "success-looking failure payload preserved" raw result.raw_output;
  (match result.disposition with
   | Tool_result.Failed class_ ->
     check string "typed failure class preserved" "workflow_rejection"
       (Tool_result.tool_failure_class_to_string class_)
   | Tool_result.Completed () -> fail "expected typed producer failure"
   | Tool_result.Deferred () -> fail "expected typed producer failure, got deferred")
;;

let test_registered_tool_dispatch_without_masc_prefix () =
  register_registered_dispatch_probe ();
  check bool "probe has no masc_ prefix" false
    (String.starts_with ~prefix:"masc_" registered_dispatch_probe_tool);
  with_exec_fixture "keeper_tool_dispatch_registered_dispatch"
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work:_ ->
      match
        Masc.Keeper_tool_registered_runtime.handle_registered_tool_with_outcome
          ~config
          ~keeper_name:meta.name
          ~name:registered_dispatch_probe_tool
          ~args:(`Assoc [])
      with
      | None -> fail "expected registered keeper tool dispatch"
      | Some execution ->
        let json = Yojson.Safe.from_string execution.raw_output in
        check string "registered tool name" registered_dispatch_probe_tool
          Yojson.Safe.Util.(member "tool" json |> to_string);
        check string "registered route" "registered"
          Yojson.Safe.Util.(member "route" json |> to_string))

let test_registered_dispatch_preserves_workflow_failure_class () =
  register_workflow_rejection_probe ();
  with_exec_fixture "keeper_tool_dispatch_registered_workflow_rejection"
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work:_ ->
      match
        Masc.Keeper_tool_registered_runtime.handle_registered_tool_with_outcome
          ~config
          ~keeper_name:meta.name
          ~name:workflow_rejection_probe_tool
          ~args:(`Assoc [])
      with
      | None -> fail "expected registered keeper tool dispatch"
      | Some execution ->
        (match execution.disposition with
         | Tool_result.Failed Tool_result.Workflow_rejection -> ()
         | Tool_result.Failed class_ ->
           fail
             ("unexpected failure class: "
              ^ Tool_result.tool_failure_class_to_string class_)
         | Tool_result.Completed () -> fail "expected typed failure"
         | Tool_result.Deferred () -> fail "expected typed failure, got deferred");
        check bool "error message preserved" true
          (String_util.contains_substring execution.raw_output "Self-approval"))

(* The name entry resolves a call name by the names the model is offered. A
   model-visible tool that is not one of the public Execute/Read/Edit names is
   checked against its declared schema before its handler can run. *)
let test_name_entry_checks_an_internal_model_name () =
  with_exec_fixture ~always_allow:true "name-entry-internal-name"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       ignore (Workspace.init config ~agent_name:None);
       let result =
         execute_call_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~name:"keeper_tasks_list"
           ~input:(`Assoc [ "task_ids", `String "task-1" ])
           ()
       in
       check bool "the wrong-typed key is a policy rejection" true
         (result.disposition = Tool_result.Failed Tool_result.Policy_rejection);
       let data = execution_data_exn "keeper_tasks_list" result in
       let open Yojson.Safe.Util in
       check string "the refusal comes from input validation"
         "agent_core_tool_middleware"
         (data |> member "validation" |> to_string);
       check string "the reason is the argument type" "invalid_args"
         (data |> member "reason" |> to_string);
       check bool "the handler did not run, so no task rows came back" true
         (data |> member "snapshot" = `Null))

(* A name that belongs to a descriptor but is not what the model sees: the
   internal name behind a public one, an operator-only name and a transport
   alias. The surface holds none of them as a model name, so the entry refuses
   each before any handler runs. *)
let test_name_entry_refuses_names_the_model_never_sees () =
  with_exec_fixture ~always_allow:true "name-entry-not-shown"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       List.iter
         (fun name ->
            let result =
              execute_call_on_full_surface
                ~config
                ~meta
                ~publication_recovery
                ~ctx_work
                ~name
                ~input:(`Assoc [])
                ()
            in
            check_frozen_surface_rejection name result;
            check string (name ^ " names the tool") name
              Yojson.Safe.Util.(
                execution_data_exn name result |> member "tool" |> to_string))
         [ "tool_read_file"; "masc_status"; "masc_tasks" ])

let validation_passes ~tool =
  List.fold_left
    (fun total reason ->
       total
       +. Masc.Otel_metric_store.metric_value_or_zero
            Masc.Otel_metric_store.metric_tool_input_validation
            ~labels:[ "tool", tool; "result", "pass"; "reason", reason ]
            ())
    0.0
    [ "valid"; "normalized"; "empty_schema"; "external_schema_subset" ]

let check_one_more_validation_pass ~tool ~before =
  check (float 0.0001)
    (tool ^ " input is checked once per call")
    (before +. 1.0)
    (validation_passes ~tool)

let test_name_entry_checks_a_call_once () =
  with_exec_fixture ~always_allow:true "name-entry-checks-once"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       ignore (Workspace.init config ~agent_name:None);
       let before = validation_passes ~tool:"keeper_tasks_list" in
       ignore
         (execute_call_on_full_surface
            ~config
            ~meta
            ~publication_recovery
            ~ctx_work
            ~name:"keeper_tasks_list"
            ~input:(`Assoc [])
            ());
       check_one_more_validation_pass ~tool:"keeper_tasks_list" ~before)

let test_bundle_checks_a_call_once () =
  with_exec_fixture
    ~require_sandbox:true
    ~always_allow:true
    ~bind_eio_context:true
    "bundle-checks-once"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let path = playground_file ~config ~meta "checked-once.txt" in
       let file_text = "one check" in
       write_file path file_text;
       let bundle =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ()
       in
       Fun.protect ~finally:bundle.cleanup @@ fun () ->
       let read =
         match find_tool_by_name bundle.tools "Read" with
         | Some tool -> tool
         | None -> fail "Read missing from the bundle"
       in
       let before = validation_passes ~tool:"tool_read_file" in
       (match Agent_core.Tool.execute read (`Assoc [ "file_path", `String path ]) with
        | Ok output ->
          check bool "the Read call returns the file" true
            (String_util.contains_substring output.Agent_core.Types.content file_text)
        | Error error ->
          failf "the Read call failed: %s" error.Agent_core.Types.message);
       check_one_more_validation_pass ~tool:"tool_read_file" ~before)

let test_workspace_memory_read_dispatch () =
  with_exec_fixture "keeper-workspace-memory-read"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let invoke input =
        execute_call_on_full_surface ~config ~meta
          ~publication_recovery ~ctx_work ~name:"keeper_workspace_memory_read" ~input () in
      let empty = invoke (`Assoc []) |> check_success_result "empty workspace" in
      check string "missing ledger is explicit" "missing"
        Yojson.Safe.Util.(member "workspace_memory" empty |> member "status" |> to_string);
      let module Ledger = Masc.Workspace_memory_ledger in
      let pending owner claim : Ledger.pending_fact =
        { fact = Ledger.Ordinary { keeper_id = owner;
            claim_sha256 = Agent_core_sha256.hex claim }; claim } in
      let writer = pending "writer" "PDF completed" in
      let reviewer = pending "reviewer" "PDF incomplete" in
      let selected = [writer; reviewer] in
      let assignments : Ledger.assignment list =
        [ { fact = writer.fact; decision = Ledger.Create_conflict "Owners disagree on PDF completion" }
        ; { fact = reviewer.fact; decision = Ledger.Join_new_conflict writer.fact } ] in
      let ledger = match Ledger.apply Ledger.empty ~selected assignments with
        | Ok ledger -> ledger
        | Error error -> fail (Ledger.apply_error_to_string error) in
      (match Ledger.save ~base_path:config.base_path ledger with
       | Ok () -> () | Error detail -> fail detail);
      let inventory = invoke (`Assoc []) |> check_success_result "inventory" in
      check int "inventory counts without listing conflicts" 1
        Yojson.Safe.Util.(member "workspace_memory" inventory |> member "conflict_count" |> to_int);
      check bool "inventory omits conflict bodies" true
        Yojson.Safe.Util.(member "workspace_memory" inventory |> member "conflicts" = `Null);
      let searched = invoke (`Assoc ["query", `String "PDF"])
        |> check_success_result "search current concern" in
      check int "query finds the conflict" 1
        Yojson.Safe.Util.(member "workspace_memory" searched |> member "matches" |> to_list |> List.length);
      let listed = invoke (`Assoc ["view", `String "index"]) |> check_success_result "list ledger" in
      let actual = Yojson.Safe.Util.(member "workspace_memory" listed |> member "conflicts" |> to_list) in
      check int "conflict summary is available" 1 (List.length actual);
      let id = Yojson.Safe.Util.(List.hd actual |> member "id" |> to_string) in
      let mixed = invoke (`Assoc ["id", `String id; "query", `String "PDF"]) in
      check string "selectors are exclusive" "failure" (outcome_label mixed.disposition);
      let fetched = invoke (`Assoc ["id", `String id]) |> check_success_result "read one conflict" in
      let members = Yojson.Safe.Util.(member "workspace_memory" fetched |> member "members" |> to_list) in
      check int "only the selected conflict's two members are returned" 2 (List.length members);
      let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path in
      Fs_compat.mkdir_p keepers_dir;
      let writer_store = Masc.Keeper_memory_os_current.path_for_keepers_dir
        ~keepers_dir ~keeper_id:"writer" in
      Fs_compat.save_file writer_store "{broken";
      let with_gap = invoke (`Assoc ["id", `String id]) |> check_success_result "read with one corrupt store" in
      let members = Yojson.Safe.Util.(member "workspace_memory" with_gap |> member "members" |> to_list) in
      let writer = List.find (fun row ->
        Yojson.Safe.Util.(member "keeper_id" row |> to_string) = "writer") members in
      check string "corrupt store is unknown, not observed absent" "unavailable"
        Yojson.Safe.Util.(member "source_state" writer |> to_string);
      let invalid = invoke (`Assoc ["id", `String "../private"]) in
      check string "unknown ID is a read, not a path" "success" (outcome_label invalid.disposition);
      let path = Filename.concat (Ledger.directory ~base_path:config.base_path) "ledger.json" in
      let channel = open_out_bin path in output_string channel "broken"; close_out channel;
      let corrupt = invoke (`Assoc []) in
      check string "corrupt store is failure" "failure" (outcome_label corrupt.disposition))
;;

let suites =
  [ ( "exact_registered_dispatch"
    , [ test_case "raw Board runtime respects typed projection" `Quick
        test_board_runtime_rejects_unknown_route
      ] )
  ; ( "calls by name"
    , [ test_case "public Read rejects unsupported range fields" `Quick
        test_public_read_rejects_unsupported_range_fields
      ; test_case "keeper_tasks_list refuses an undeclared owner" `Quick
        test_tasks_list_refuses_an_undeclared_owner
      ; test_case "Write refuses an undeclared mode" `Quick
        test_write_refuses_an_undeclared_mode
      ; test_case "public Read rejects offset without dispatch enrichment" `Quick
        test_public_read_accepts_offset_without_enrichment
      ; test_case "missing file is failure" `Quick
        test_execute_with_outcome_missing_file_is_failure
      ; test_case "workspace memory read dispatch preserves shared attribution" `Quick
        test_workspace_memory_read_dispatch
      ; test_case "model-visible local tools dispatch to runtime handlers" `Quick
        test_model_visible_local_tools_dispatch_to_runtime_handlers
      ; test_case "Grep resolves a relative path against cwd" `Quick
        test_grep_resolves_relative_path_against_cwd
      ; test_case "constitution tools dispatch by name" `Quick
        test_constitution_tools_dispatch_by_name
      ; test_case "constitution removal leaves a reasoned digest" `Quick
        test_constitution_remove_leaves_a_reasoned_digest
      ; test_case "later Keeper reads removal history" `Quick
        test_constitution_history_is_visible_to_later_keeper
      ; test_case "keeper_task_claim accepts explicit task_id" `Quick
        test_keeper_task_claim_accepts_specific_task_id
      ; test_case "keeper_task_claim rejects unclaimable or malformed explicit task_id without auto-claim" `Quick
        test_keeper_task_claim_explicit_unclaimable_rejects_without_auto_claim
      ; test_case "keeper_task_claim with omitted task_id auto-claims highest priority" `Quick
        test_keeper_task_claim_omitted_task_id_auto_claims_highest_priority
      ; test_case "keeper_task_claim keeps the receipt inline for a large contract" `Quick
          test_claim_preserves_the_receipt_when_requirements_do_not_fit
      ; test_case "unknown tool returns exact error" `Quick
        test_unknown_tool_returns_exact_error
      ; test_case "model-visible WebSearch reaches misc runtime" `Quick
        test_model_visible_web_search_dispatches_to_misc_runtime
      ; test_case "model-visible WebFetch reaches misc runtime" `Quick
        test_model_visible_web_fetch_dispatches_to_misc_runtime
      ; test_case "model-visible masc_ask records the question" `Quick
        test_model_visible_masc_ask_records_the_question
      ; test_case "public WebFetch rejects localhost after Gate" `Quick
        test_public_masc_web_fetch_rejects_localhost_after_gate
      ; test_case "task FSM errors require explicit failure_class" `Quick
        test_tool_result_does_not_infer_task_fsm_rejections_from_message
      ; test_case "tool_execute raw cmd requires typed Shell IR" `Quick
        test_tool_execute_raw_cmd_requires_typed_shell_ir
      ; test_case "tool_execute command form is admitted and runs" `Quick
        test_tool_execute_command_form_is_admitted_and_runs
      ; test_case "tool_execute empty input names all three forms" `Quick
        test_tool_execute_empty_input_names_both_forms
      ; test_case "name entry checks an internal model name" `Quick
        test_name_entry_checks_an_internal_model_name
      ; test_case "name entry refuses names the model never sees" `Quick
        test_name_entry_refuses_names_the_model_never_sees
      ; test_case "name entry checks a call once" `Quick
        test_name_entry_checks_a_call_once
      ; test_case "bundle checks a call once" `Quick
        test_bundle_checks_a_call_once
      ; test_case "Agent Core handler threads Eio context to keeper dispatch" `Quick
        test_agent_core_handler_threads_eio_context_to_keeper_dispatch
      ; test_case "Agent Core handler broadcasts the keeper turn asked per call" `Quick
        test_agent_core_handler_broadcasts_the_keeper_turn_asked_per_call
      ; test_case "registered dispatch does not require masc_ prefix" `Quick
        test_registered_tool_dispatch_without_masc_prefix
      ; test_case "registered dispatch preserves workflow failure class" `Quick
        test_registered_dispatch_preserves_workflow_failure_class
      ; test_case "success payload containing error data stays success" `Quick
        test_success_payload_with_error_data_stays_success
      ; test_case "malformed JSON-looking success stays success" `Quick
        test_malformed_json_looking_success_stays_success
      ; test_case "only typed producer failure is failure" `Quick
        test_only_typed_producer_failure_is_failure
      ] )
  ]
